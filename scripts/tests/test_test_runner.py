"""Tests for the parallel batch handling in modules/test_runner.py."""

import sys
import threading
import unittest
from pathlib import Path
from unittest import mock

# The scripts import `modules.*` relative to scripts/, so mirror that here.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from modules import test_runner  # noqa: E402


class SlotTest(unittest.TestCase):
    """Concurrent flutter processes must never share a kernel cache file."""

    def test_running_batches_never_share_a_slot_define(self) -> None:
        """The slot define is unique among batches running at the same time."""
        workers = 3
        lock = threading.Lock()
        running: list[str] = []
        clashes: list[str] = []
        seen: set[str] = set()
        # Holds each fake process open until `workers` of them overlap.
        barrier = threading.Barrier(workers, timeout=10)

        def fake_spawn(project_dir, bid, cmd, prog):
            """Stand in for flutter: record the define held while "running"."""
            define = next(a for a in cmd if a.startswith("--dart-define="))
            with lock:
                if define in running:
                    clashes.append(define)
                running.append(define)
                seen.add(define)
            barrier.wait()
            with lock:
                running.remove(define)
            return 0, ""

        # Enough files for several rounds of full concurrency, so slots recycle.
        files = [f"test/f{i}_test.dart" for i in range(workers * 3)]
        with mock.patch.object(test_runner, "_spawn", fake_spawn):
            self.assertTrue(test_runner.run_files(Path("."), files, workers))
        self.assertEqual(clashes, [])
        # Reuse, not one cache per batch: exactly one define per worker.
        self.assertEqual(len(seen), workers)


if __name__ == "__main__":
    unittest.main()
