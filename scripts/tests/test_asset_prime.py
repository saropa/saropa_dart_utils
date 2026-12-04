"""Tests for modules/asset_prime.py."""

import sys
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

# The scripts import `modules.*` relative to scripts/, so mirror that here.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from modules import asset_prime, test_runner  # noqa: E402


class PrimeTest(unittest.TestCase):
    """No batch may start beside the one that builds the shared assets."""

    def test_first_file_is_alone_and_none_is_lost(self) -> None:
        """The priming batch holds one file; the rest keep their order."""
        files = [f"f{i}" for i in range(40)]
        batches = asset_prime.primed_batches(files, 4, test_runner.make_batches)
        self.assertEqual(batches[0], ["f0"])
        self.assertEqual([f for b in batches for f in b], files)

    def test_zero_or_one_file(self) -> None:
        """Short selections add no empty batch."""
        batcher = test_runner.make_batches
        self.assertEqual(asset_prime.primed_batches([], 4, batcher), [])
        self.assertEqual(asset_prime.primed_batches(["a"], 4, batcher), [["a"]])

    def test_others_wait_for_batch_one(self) -> None:
        """Batch 1 ends before any other batch starts."""
        events: list[str] = []

        def run_one(bid, files):
            """Record start and end; batch 1 stays open for a moment."""
            events.append(f"start {bid}")
            if bid == 1:
                threading.Event().wait(0.3)  # Time for an ungated batch to slip in.
            events.append(f"end {bid}")
            return 0

        gated = asset_prime.gate_on_first(run_one)
        with ThreadPoolExecutor(max_workers=3) as pool:
            futures = [pool.submit(gated, i, []) for i in (1, 2, 3)]
        self.assertEqual([f.result() for f in futures], [0, 0, 0])
        self.assertEqual(events[:2], ["start 1", "end 1"])

    def test_a_crashing_first_batch_releases_the_others(self) -> None:
        """An exception in batch 1 must not leave later batches waiting."""
        def run_one(bid, files):
            """Fail only the priming batch."""
            if bid == 1:
                raise OSError("flutter missing")
            return 0

        gated = asset_prime.gate_on_first(run_one)
        with ThreadPoolExecutor(max_workers=2) as pool:
            first, second = pool.submit(gated, 1, []), pool.submit(gated, 2, [])
            self.assertEqual(second.result(timeout=10), 0)
        self.assertIsInstance(first.exception(), OSError)


if __name__ == "__main__":
    unittest.main()
