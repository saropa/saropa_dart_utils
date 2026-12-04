"""Tests for modules/process_tree.py."""

import subprocess
import sys
import threading
import unittest
from pathlib import Path
from unittest import mock

# The scripts import `modules.*` relative to scripts/, so mirror that here.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from modules import process_tree  # noqa: E402

# Parent that starts a grandchild sharing its output pipe, then both idle.
PARENT = """
import subprocess, sys, time
subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
print("ready", flush=True)
time.sleep(60)
"""


class ProcessTreeTest(unittest.TestCase):
    """The watchdog must end the whole tree, or fail with an explanation."""

    def test_real_tree_is_killed_and_its_pipe_closes(self) -> None:
        """Runs the real kill on this system, with a grandchild on the pipe."""
        proc = subprocess.Popen([sys.executable, "-c", PARENT],
                                stdout=subprocess.PIPE, text=True)
        self.assertEqual(proc.stdout.readline().strip(), "ready")
        process_tree.kill_tree(proc)
        # End of file arrives only once every process holding the pipe is gone.
        reader = threading.Thread(target=proc.stdout.read, daemon=True)
        reader.start()
        reader.join(timeout=20)
        self.assertFalse(reader.is_alive())
        proc.wait(timeout=20)
        proc.stdout.close()

    def test_descendants_from_ps_output(self) -> None:
        """Children and grandchildren are found; strangers and noise are not."""
        listing = "  10     1\n 11 10\n 12 11\n 13 10\n 20 1\nPID PPID\n\n"
        self.assertEqual(sorted(process_tree.descendants(10, listing)), [11, 12, 13])

    def test_posix_kills_every_descendant_without_taskkill(self) -> None:
        """On a non-Windows system the tree comes from ps and dies by signal."""
        done = subprocess.CompletedProcess([], 0, stdout="11 10\n12 11\n")
        # The second kill finds its process already gone, which is not an error.
        with mock.patch.object(process_tree.platform_mod, "is_windows",
                               return_value=False), \
                mock.patch.object(process_tree.subprocess, "run",
                                  return_value=done) as run, \
                mock.patch.object(process_tree.os, "kill",
                                  side_effect=[None, ProcessLookupError, None]) as kill:
            process_tree.kill_tree(mock.Mock(pid=10))
        self.assertEqual(run.call_args.args[0][0], "ps")
        self.assertEqual([c.args[0] for c in kill.call_args_list], [10, 11, 12])

    def test_output_still_open_after_a_kill_prints_the_manual_step(self) -> None:
        """An orphan holding the pipe is reported instead of waited on silently."""
        with mock.patch.object(process_tree, "kill_tree") as kill, \
                mock.patch.object(process_tree, "KILL_GRACE_SECONDS", 0.01), \
                mock.patch.object(process_tree.ui, "print_error") as error:
            process_tree.kill_and_confirm(mock.Mock(pid=10), threading.Event())
        kill.assert_called_once()
        self.assertIn("by hand", error.call_args.args[0])

    def test_output_ending_after_a_kill_is_quiet(self) -> None:
        """No warning when the run finishes within the grace period."""
        done = threading.Event()
        # The kill itself ends the output, as it does when the whole tree dies.
        with mock.patch.object(process_tree, "kill_tree",
                               side_effect=lambda proc: done.set()), \
                mock.patch.object(process_tree.ui, "print_error") as error:
            process_tree.kill_and_confirm(mock.Mock(pid=10), done)
        error.assert_not_called()

    def test_missing_tool_is_reported_and_parent_killed(self) -> None:
        """Without ps or taskkill the failure is visible, not silent."""
        proc = mock.Mock(pid=10)
        with mock.patch.object(process_tree.subprocess, "run",
                               side_effect=FileNotFoundError("no tool")), \
                mock.patch.object(process_tree.ui, "print_error") as error:
            process_tree.kill_tree(proc)
        proc.kill.assert_called_once_with()
        self.assertIn("PID 10", error.call_args.args[0])


if __name__ == "__main__":
    unittest.main()
