"""Build the shared test assets once before flutter processes run side by side.

Constraint (Flutter 3.50.1 flutter_tools): every `flutter test` process writes
build/unit_test_assets. When the bundle is stale, for example right after a
pubspec.yaml version bump, writeBundle (bundle_builder.dart) deletes the whole
directory and rewrites it; _needsRebuild (commands/test.dart) skips that once
the bundle is current. So the first batch runs alone and leaves it current.

Not covered: NativeAssetsManifest.json is copied there by every process
(commands/test.dart). A clash on that copy is left to the single retry (see
flutter_clash). Editing pubspec.yaml or an asset during a run makes the bundle
stale again, and a `flutter test` started outside this runner is not
coordinated with it.
"""

from __future__ import annotations

import threading
from typing import Callable

BatchRunner = Callable[[int, list[str]], int]
Batcher = Callable[[list[str], int], list[list[str]]]


def primed_batches(files: list[str], workers: int, batcher: Batcher) -> list[list[str]]:
    """Batch `files` with the first file alone, keeping the serial part short."""
    # With no second file there is nothing to run beside it.
    if len(files) < 2:
        return batcher(files, workers)
    return [files[:1], *batcher(files[1:], workers)]


def gate_on_first(run_one: BatchRunner) -> BatchRunner:
    """Wrap `run_one` so batches after batch 1 wait until batch 1 has finished.

    Batch 1 must be submitted first: a FIFO pool then always starts it, so the
    waiting batches cannot occupy every worker ahead of it.
    """
    primed = threading.Event()

    def run(bid: int, files: list[str]) -> int:
        """Run batch 1 at once; hold any other batch until it is done."""
        if bid != 1:
            primed.wait()
            return run_one(bid, files)
        try:
            return run_one(bid, files)
        finally:
            # Set even on an exception, or the other batches would wait forever.
            primed.set()

    return run
