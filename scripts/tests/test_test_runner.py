"""Tests for the parallel batch handling in modules/test_runner.py."""

import sys
import tempfile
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

        def fake_spawn(project_dir, bid, cmd, prog, state):
            """Stand in for flutter: record the define held while "running"."""
            define = next(a for a in cmd if a.startswith("--dart-define="))
            with lock:
                if define in running:
                    clashes.append(define)
                running.append(define)
                seen.add(define)
            # Batch 1 primes the assets alone, so it cannot meet the barrier.
            if bid != 1:
                barrier.wait()
            with lock:
                running.remove(define)
            return 0, ""

        # Enough files for several rounds of full concurrency, so slots recycle.
        # One extra file is the priming batch, leaving whole rounds behind it.
        files = [f"test/f{i}_test.dart" for i in range(workers * 3 + 1)]
        # A temporary checkout, so the runner lock never touches the real build/.
        with tempfile.TemporaryDirectory() as checkout, \
                mock.patch.object(test_runner, "_spawn", fake_spawn):
            self.assertTrue(test_runner.run_files(Path(checkout), files, workers))
        self.assertEqual(clashes, [])
        # Reuse, not one cache per batch: exactly one define per worker.
        self.assertEqual(len(seen), workers)


def _emit(prog, state, bid, path, results, load_error=None):
    """Feed json-reporter events for one suite through the real event handler."""
    def send(ev):
        test_runner._handle_event(ev, bid, state, prog)

    send({"type": "suite", "suite": {"id": 0, "path": path}})
    for tid, result in enumerate(results, 1):
        # A load error is reported on the suite's "loading <path>" pseudo-test.
        name = f"loading {path}" if load_error else f"case {tid}"
        send({"type": "testStart", "test": {"id": tid, "name": name, "suiteID": 0}})
        if load_error:
            send({"type": "error", "testID": tid, "error": load_error})
        send({"type": "testDone", "testID": tid, "result": result})


# The failure text of the kernel cache collision, as dart:io words it.
CLASH = "PathExistsException: Cannot copy file to 'build/test_cache/a.dill' (errno = 183)"


class RetryTest(unittest.TestCase):
    """Only a batch's final attempt may count toward the totals and the report."""

    def _run(self, attempts, prog=None):
        """Run one batch against scripted attempts; return (code, prog, calls)."""
        prog = prog or test_runner.Progress(total_files=1)
        prog.free_slots.put(0)
        calls: list[int] = []

        def fake_spawn(project_dir, bid, cmd, prog_, state):
            """Replay the next scripted attempt instead of starting flutter."""
            step = attempts[len(calls)]
            calls.append(1)
            return step(prog_, state)

        # sleep is patched out so the retry back-off does not slow the test.
        with mock.patch.object(test_runner, "_spawn", fake_spawn), \
                mock.patch.object(test_runner.time, "sleep"):
            code = test_runner._run_batch(Path("."), 1, ["test/a_test.dart"], prog)
        return code, prog, len(calls)

    @staticmethod
    def _step(results, code, raw="", load_error=None):
        """Build one scripted attempt over test/a_test.dart."""
        def step(prog, state):
            _emit(prog, state, 1, "test/a_test.dart", results, load_error)
            return code, raw
        return step

    def test_passing_retry_discards_the_failed_attempt(self) -> None:
        """Failures and counts from a retried attempt vanish."""
        code, prog, calls = self._run([
            self._step(["success", "error"], 1, raw=CLASH),
            self._step(["success", "success"], 0),
        ])
        self.assertEqual((code, calls, prog.tests_done), (0, 2, 2))
        self.assertEqual(prog.failed, {})
        self.assertEqual(prog.raw_failures, [])

    def test_retry_keeps_other_workers_results(self) -> None:
        """Results another batch adds during the attempt survive the retraction."""
        def first(prog, state):
            _emit(prog, state, 1, "test/a_test.dart", ["failure"])
            # Another worker reports while this attempt is still running.
            _emit(prog, test_runner._new_state(), 2, "test/b_test.dart",
                  ["success", "failure"])
            return 1, CLASH

        _, prog, _ = self._run([first, self._step(["success"], 0)])
        self.assertEqual(prog.tests_done, 3)
        self.assertEqual(list(prog.failed), ["test/b_test.dart"])

    def test_retry_without_a_test_result_keeps_raw_output(self) -> None:
        """A stale first-attempt failure must not hide the retry's raw output."""
        code, prog, _ = self._run([
            self._step(["failure"], 1, raw=CLASH),
            self._step([], 1, raw="compiler exploded"),
        ])
        self.assertEqual((code, prog.tests_done, prog.failed), (1, 0, {}))
        self.assertIn("compiler exploded", prog.raw_failures[0])

    def test_collision_in_raw_output_is_retried(self) -> None:
        """The PathExistsException copy failure printed by flutter is transient."""
        _, _, calls = self._run([self._step([], 1, raw=CLASH), self._step([], 0)])
        self.assertEqual(calls, 2)

    def test_collision_on_suite_load_is_retried(self) -> None:
        """The same failure reported as a suite load error is retried too."""
        code, prog, calls = self._run([
            self._step(["error"], 1, load_error=CLASH),
            self._step(["success"], 0),
        ])
        self.assertEqual((code, calls, prog.tests_done, prog.failed), (0, 2, 1, {}))

    def test_a_test_throwing_the_exception_is_not_retried(self) -> None:
        """An ordinary test result mentioning the exception is a real failure."""
        def step(prog, state):
            _emit(prog, state, 1, "test/a_test.dart", [])
            for ev in (
                {"type": "testStart", "test": {"id": 1, "name": "copies", "suiteID": 0}},
                {"type": "print", "testID": 1, "message": CLASH},
                {"type": "error", "testID": 1, "error": CLASH},
                {"type": "testDone", "testID": 1, "result": "error"},
            ):
                test_runner._handle_event(ev, 1, state, prog)
            return 1, ""

        code, prog, calls = self._run([step])
        self.assertEqual((code, calls, prog.tests_done), (1, 1, 1))
        self.assertEqual(list(prog.failed), ["test/a_test.dart"])

    def test_unrelated_exists_error_in_raw_output_is_not_retried(self) -> None:
        """Only the failed-copy wording counts, not every PathExistsException."""
        _, _, calls = self._run([
            self._step([], 1, raw="PathExistsException: Cannot create file"),
        ])
        self.assertEqual(calls, 1)

    def test_translated_collision_is_retried(self) -> None:
        """A reworded, translated message still counts by class, path and errno."""
        raw = ("PathExistsException: Impossible de copier, path = "
               "'C:\\p\\build\\test_cache\\a.dill' (OS Error: existe, errno = 183)")
        _, _, calls = self._run([self._step([], 1, raw=raw), self._step([], 0)])
        self.assertEqual(calls, 2)


class DiscardedAttemptTest(unittest.TestCase):
    """A retry must not make the first attempt's failures disappear."""

    def test_passing_retry_still_reports_the_first_attempt(self) -> None:
        """The run passes, and the report shows the failure, output and reason."""
        # Borrows the scripted-attempt helpers without rerunning RetryTest.
        helper = RetryTest()
        with mock.patch("builtins.print") as printed:
            code, prog, _ = helper._run([
                helper._step(["success", "failure"], 1, raw=CLASH),
                helper._step(["success", "success"], 0),
            ])
            self.assertTrue(test_runner._report(prog, [code]))
        shown = "\n".join(str(c.args[0]) for c in printed.call_args_list if c.args)
        for expected in ("RETRY batch 1 (file collision in flutter output)",
                         "Failed on first attempt", "retried: file collision",
                         "test/a_test.dart\n--- case 2", "errno = 183"):
            self.assertIn(expected, shown)


class WatchdogTest(unittest.TestCase):
    """A watchdog kill is recorded even when buffered output arrives after it."""

    def test_lines_drained_after_a_kill_do_not_hide_the_stall(self) -> None:
        """The stall marker survives output that resets the silence clock."""
        dead = threading.Event()

        def output():
            """Stay silent until killed, then drain one buffered line."""
            dead.wait(10)
            yield "buffered line\n"

        proc = mock.Mock(pid=10, stdout=output())
        proc.wait.return_value = 1
        # Tiny limits so the real watchdog thread fires almost at once.
        with mock.patch.object(test_runner.subprocess, "Popen", return_value=proc), \
                mock.patch.object(test_runner, "STALL_SECONDS", 0.05), \
                mock.patch.object(test_runner, "WATCH_POLL_SECONDS", 0.01), \
                mock.patch.object(test_runner.process_tree, "kill_tree",
                                  side_effect=lambda p: dead.set()):
            code, raw = test_runner._spawn(
                Path("."), 1, ["flutter"], test_runner.Progress(total_files=1),
                test_runner._new_state())
        self.assertEqual(code, 1)
        self.assertIn("buffered line", raw)
        self.assertIn(test_runner.STALL_MARKER, raw)


class EmptySelectionTest(unittest.TestCase):
    """Nothing to run is neither a crash nor a pass."""

    def test_no_files_fails_with_a_message(self) -> None:
        """run_files returns False, explains, and starts nothing."""
        with mock.patch.object(test_runner, "_spawn") as spawn, \
                mock.patch.object(test_runner.ui, "print_error") as error:
            self.assertFalse(test_runner.run_files(Path("."), [], 4))
        spawn.assert_not_called()
        self.assertIn("no tests ran", error.call_args.args[0])


class ConcurrentRetractionTest(unittest.TestCase):
    """Rollback must stay exact while other threads write the same Progress."""

    WORKERS = 8
    PER_ATTEMPT = 25  # Test results emitted by each attempt of each batch.

    def setUp(self) -> None:
        """Force very frequent thread switches, to widen any race window."""
        self.addCleanup(sys.setswitchinterval, sys.getswitchinterval())
        sys.setswitchinterval(1e-6)

    def _fake_spawn(self):
        """Scripted flutter: attempt one fails and clashes, attempt two nearly passes."""
        # Lines all first attempts up so their writes and rollbacks overlap.
        barrier = threading.Barrier(self.WORKERS, timeout=30)
        attempts: dict[int, int] = {}

        def spawn(project_dir, bid, cmd, prog, state):
            """Emit this attempt's results through the real event handler."""
            attempts[bid] = attempts.get(bid, 0) + 1  # One thread per bid.
            first = attempts[bid] == 1
            if first:
                barrier.wait()
            results = ["failure"] * self.PER_ATTEMPT if first else (
                ["success"] * (self.PER_ATTEMPT - 1) + ["failure"])
            # Two batches per file, so rollbacks also share one failure list.
            _emit(prog, state, bid, f"test/f{bid % (self.WORKERS // 2)}_test.dart",
                  results)
            return 1, CLASH if first else ""

        return spawn

    def _run_round(self):
        """Run every batch on its own thread against one shared Progress."""
        prog = test_runner.Progress(total_files=self.WORKERS)
        for slot in range(self.WORKERS):
            prog.free_slots.put(slot)
        with mock.patch.object(test_runner, "_spawn", self._fake_spawn()):
            threads = [threading.Thread(
                target=test_runner._run_batch,
                args=(Path("."), bid, [f"b{bid}"], prog)) for bid in range(self.WORKERS)]
            for thread in threads:
                thread.start()
            for thread in threads:
                thread.join(timeout=60)
        return prog

    def test_parallel_retries_leave_exactly_the_final_attempts(self) -> None:
        """Many batches fail, retract and rerun at once without losing a result."""
        files = {f"test/f{i}_test.dart": 2 for i in range(self.WORKERS // 2)}
        # Patched once around all rounds: sleep skips the back-off, print the noise.
        for _ in range(20):
            with mock.patch.object(test_runner.time, "sleep"), \
                    mock.patch("builtins.print"):
                prog = self._run_round()
            self.assertEqual(prog.tests_done, self.WORKERS * self.PER_ATTEMPT)
            self.assertEqual(prog.done_files, self.WORKERS)
            self.assertEqual({f: len(c) for f, c in prog.failed.items()}, files)
            self.assertEqual((prog.running, prog.raw_failures), ({}, []))


if __name__ == "__main__":
    unittest.main()
