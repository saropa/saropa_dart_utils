"""Tests for modules/run_lock.py and its use by the test runner."""

import errno
import os
import signal
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[1]
# The scripts import `modules.*` relative to scripts/, so mirror that here.
sys.path.insert(0, str(SCRIPTS))

from modules import run_lock, test_runner  # noqa: E402

# Child program: take the lock, print its own process id, then hold until killed.
# The id is printed because under a Windows venv, sys.executable is a redirector
# and the Popen pid is not the pid of the interpreter that holds the lock.
HOLDER = """
import os, sys, time
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from modules import run_lock
with run_lock.checkout_lock(Path(sys.argv[2])):
    print(os.getpid(), flush=True)
    time.sleep(60)
"""


class RunLockTest(unittest.TestCase):
    """Only one runner per checkout, and a dead runner never blocks the next."""

    def setUp(self) -> None:
        """Give each test its own checkout without a build/ directory."""
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.checkout = Path(temp.name)

    def test_second_holder_is_refused_then_admitted_after_release(self) -> None:
        """The lock is exclusive while held and free afterwards."""
        with run_lock.checkout_lock(self.checkout):
            with self.assertRaises(run_lock.CheckoutBusy):
                with run_lock.checkout_lock(self.checkout):
                    pass
        with run_lock.checkout_lock(self.checkout):
            pass

    def test_a_killed_holder_leaves_no_stale_lock(self) -> None:
        """Another process holds the lock, is named, is killed, and frees it."""
        child = subprocess.Popen(
            [sys.executable, "-c", HOLDER, str(SCRIPTS), str(self.checkout)],
            stdout=subprocess.PIPE, text=True)
        # Cleanups run last-in first: kill, reap, then close the pipe.
        self.addCleanup(child.stdout.close)
        self.addCleanup(child.wait)
        self.addCleanup(child.kill)
        holder = int(child.stdout.readline())
        with self.assertRaisesRegex(run_lock.CheckoutBusy,
                                    f"last recorded owner: PID {holder}\\)"):
            with run_lock.checkout_lock(self.checkout):
                pass
        # Kills the lock holder itself; Windows treats SIGTERM as a hard kill.
        os.kill(holder, getattr(signal, "SIGKILL", signal.SIGTERM))
        child.wait(timeout=20)
        # The lock file is still there; only the OS lock is gone.
        self.assertTrue((self.checkout / run_lock.LOCK_RELATIVE).exists())
        with run_lock.checkout_lock(self.checkout):
            pass

    def test_only_contention_errors_mean_busy(self) -> None:
        """Contention is translated; any other locking failure surfaces as is."""
        for code in (errno.EACCES, errno.EAGAIN, errno.EDEADLK):
            with mock.patch.object(run_lock, "_set_lock",
                                   side_effect=OSError(code, "held")):
                with self.assertRaises(run_lock.CheckoutBusy):
                    with run_lock.checkout_lock(self.checkout):
                        pass
        with mock.patch.object(run_lock, "_set_lock",
                               side_effect=OSError(errno.ENOSYS, "no locks")):
            with self.assertRaises(OSError) as raised:
                with run_lock.checkout_lock(self.checkout):
                    pass
        self.assertNotIsInstance(raised.exception, run_lock.CheckoutBusy)
        self.assertEqual(raised.exception.errno, errno.ENOSYS)

    def test_runner_refuses_a_busy_checkout_without_starting_flutter(self) -> None:
        """run_files fails and spawns nothing while the checkout is held."""
        with run_lock.checkout_lock(self.checkout), \
                mock.patch.object(test_runner, "_spawn") as spawn, \
                mock.patch.object(test_runner.ui, "print_error") as error:
            self.assertFalse(
                test_runner.run_files(self.checkout, ["test/a_test.dart"], 1))
        spawn.assert_not_called()
        self.assertIn("Another test runner", error.call_args.args[0])


if __name__ == "__main__":
    unittest.main()
