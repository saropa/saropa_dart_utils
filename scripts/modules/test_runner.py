"""Parallel `flutter test` runner with live progress (STEP 5 of publish.py).

Why: one blocking `flutter test` over 450+ files prints nothing until the end.
Here the selected files are split into batches run by a small worker pool, each
batch a `flutter test --no-pub --reporter json` subprocess whose events feed a
shared progress line (files done, percent, elapsed, running files, failures).
Concurrent processes share build/, so each one gets its own kernel cache file
(see SLOT_DEFINE), the shared assets are built before the fan-out (asset_prime)
and only one runner may use a checkout (run_lock).
"""

from __future__ import annotations

import json
import math
import os
import queue
import subprocess
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path

from . import asset_prime, flutter_clash, process_tree, retry_log, run_lock, ui
from . import platform as platform_mod

MAX_DEFAULT_WORKERS = 4  # Dart toolchain is CPU-bound; more workers do not help.
MAX_BATCH_FILES = 10  # Cap so progress advances in small steps.
# Silence longer than this means a hung batch (slowest legit file emits within
# seconds); see _watchdog. Single source of truth for the stall limit.
STALL_SECONDS = 240
WATCH_POLL_SECONDS = 5  # How often the watchdog checks for silence.
STALL_MARKER = "STALLED"  # Appended to raw output when the watchdog killed a batch.
# flutter_tools names its cache under build/test_cache/ by a hash of the dart
# defines. With identical defines, concurrent processes copy onto the same file,
# and one fails a suite load with PathExistsException (Windows errno 183). A
# per-slot value gives each running process its own file. No Dart code reads it.
SLOT_DEFINE = "SAROPA_TEST_SLOT"


def format_elapsed(seconds: float) -> str:
    """Format seconds as `XmYYs`; shared by every release-step progress line."""
    secs = int(seconds)
    return f"{secs // 60}m{secs % 60:02d}s"


def default_workers() -> int:
    """Default worker count: min(cpu_count, 4)."""
    return max(1, min(os.cpu_count() or 1, MAX_DEFAULT_WORKERS))


def make_batches(files: list[str], workers: int) -> list[list[str]]:
    """Split files into ~3 batches per worker (capped) for steady progress."""
    size = max(1, min(MAX_BATCH_FILES, math.ceil(len(files) / (workers * 3))))
    return [files[i:i + size] for i in range(0, len(files), size)]


@dataclass
class Progress:
    """Shared, lock-protected state read by the progress printer."""

    total_files: int
    lock: threading.Lock = field(default_factory=threading.Lock)
    done_files: int = 0
    tests_done: int = 0
    running: dict[int, str] = field(default_factory=dict)  # batch id -> file
    failed: dict[str, list[str]] = field(default_factory=dict)  # file -> output
    raw_failures: list[str] = field(default_factory=list)  # non-test failures
    # Output of retried first attempts: reported, but not part of the result.
    discarded: list[str] = field(default_factory=list)
    start: float = field(default_factory=time.monotonic)
    # Slot numbers not held by a running batch; filled by run_files.
    free_slots: queue.SimpleQueue = field(default_factory=queue.SimpleQueue)


def _handle_event(ev: dict, bid: int, state: dict, prog: Progress) -> None:
    """Fold one json-reporter event into batch state and shared progress."""
    kind = ev.get("type")
    if kind == "suite":
        state["suites"][ev["suite"]["id"]] = ev["suite"]["path"]
    elif kind == "testStart":
        t = ev["test"]
        state["tests"][t["id"]] = (t.get("name", "?"), t.get("suiteID"))
        with prog.lock:
            prog.running[bid] = _short(state["suites"].get(t.get("suiteID"), ""))
    elif kind in ("error", "print"):
        message = ev.get("error") or ev.get("message") or ""
        state["text"].setdefault(ev["testID"], []).append(message)
        if kind == "error":
            state["text"][ev["testID"]].append(ev.get("stackTrace", ""))
            # A suite that cannot load reports a collision as a json error on its
            # "loading <path>" pseudo-test, so it never reaches the raw output.
            # Errors from real tests are skipped: they are results, not clashes.
            name = state["tests"].get(ev["testID"], ("", None))[0]
            if name.startswith("loading ") and flutter_clash.is_clash(message):
                state["lock"] = True
    elif kind == "testDone" and not ev.get("hidden"):
        _finish_test(ev, state, prog)


def _new_state() -> dict:
    """Fresh bookkeeping for one attempt at a batch."""
    # "done" and "failures" mirror what this attempt added to the shared Progress,
    # so that exactly that can be taken back if the attempt is retried.
    return {"suites": {}, "tests": {}, "text": {},
            "done": 0, "failures": [], "lock": False}


def _retract(state: dict, prog: Progress) -> None:
    """Remove a discarded attempt's test count and failures from `prog`."""
    # Subtracts this attempt's own entries rather than restoring a snapshot,
    # because other workers update the same Progress while the attempt runs.
    with prog.lock:
        prog.tests_done -= state["done"]
        for file, chunk in state["failures"]:
            chunks = prog.failed[file]
            chunks.remove(chunk)
            # An empty list would still count as a failing file in the display.
            if not chunks:
                del prog.failed[file]


def _short(path: str) -> str:
    """Trim an absolute suite path to its test/... tail for display."""
    norm = path.replace("\\", "/")
    return norm[norm.rfind("/test/") + 1:] if "/test/" in norm else norm


def _finish_test(ev: dict, state: dict, prog: Progress) -> None:
    """Count a finished test; on failure, record output and announce at once."""
    name, suite_id = state["tests"].get(ev["testID"], ("?", None))
    file = _short(state["suites"].get(suite_id, "?"))
    with prog.lock:
        prog.tests_done += 1
        state["done"] += 1  # Remembered per attempt for _retract.
        if ev.get("result") in ("failure", "error"):
            body = "\n".join(state["text"].get(ev["testID"], []))
            chunk = f"--- {name}\n{body}"
            prog.failed.setdefault(file, []).append(chunk)
            state["failures"].append((file, chunk))
            print(f"\r{' ' * 78}\r  FAIL  {file}: {name}", flush=True)


def _run_batch(project_dir: Path, bid: int, files: list[str], prog: Progress) -> int:
    """Run one batch (retrying once on a Flutter cache lock); return exit code."""
    # Never blocks: there are as many slots as pool workers. The batch id would
    # not do, because two batches with the same id modulo workers can overlap.
    slot = prog.free_slots.get()
    try:
        for attempt in (1, 2):
            state = _new_state()
            code, raw = _spawn(project_dir, bid, _flutter_cmd(slot, files), prog, state)
            # Cache-lock clashes and watchdog kills are both transient: retry once.
            # `raw` holds only non-json lines, so test output cannot trigger this.
            reason = flutter_clash.retry_reason(
                STALL_MARKER in raw, raw, state["lock"])
            if code == 0 or reason is None or attempt == 2:
                break
            # Only the final attempt counts; the retry reruns every file. Any FAIL
            # line already printed is explained by the message below.
            _retract(state, prog)
            # Kept for the report: a failure unrelated to the trigger may not
            # recur, and must not disappear just because the rerun passed.
            entry = retry_log.describe(
                f"batch {bid} ({', '.join(files)}), retried: {reason}",
                state["failures"], raw)
            with prog.lock:
                prog.discarded.append(entry)
            print(f"\r{' ' * 78}\r  RETRY batch {bid} ({reason}): "
                  "rerunning; first attempt is listed in the report", flush=True)
            time.sleep(5)  # Let the lock holder / killed tree release before retrying.
    finally:
        # Returned even on an exception, so a later batch is not left waiting.
        prog.free_slots.put(slot)
    with prog.lock:
        prog.done_files += len(files)
        prog.running.pop(bid, None)
        # Exit != 0 with no test failure in the final attempt = compile/launch
        # error: keep raw, or the run would fail without showing why.
        if code != 0 and not state["failures"]:
            prog.raw_failures.append(f"batch {bid} ({', '.join(files)}):\n{raw}")
    return code


def _flutter_cmd(slot: int, files: list[str]) -> list[str]:
    """Build the `flutter test` command for the batch running in `slot`."""
    # Slots are reused across batches, so each cache file stays warm.
    return ["flutter", "test", "--no-pub", "--reporter", "json",
            f"--dart-define={SLOT_DEFINE}={slot}", *files]


def _spawn(project_dir: Path, bid: int, cmd: list[str], prog: Progress,
           state: dict) -> tuple[int, str]:
    """Start one batch's flutter test command and stream its json events.

    `state` comes from _new_state and is filled in for the caller to inspect.
    """
    raw: list[str] = []
    proc = subprocess.Popen(
        cmd, cwd=project_dir, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, shell=platform_mod.get_shell_mode(), encoding="utf-8", errors="replace",
    )
    # Stall watchdog: a flutter test process can go silent with no tester child
    # (observed: 3 batches idle 22 min, same files pass alone in 11s), which
    # blocked the stdout loop below forever and hung the whole publish. Killing
    # the process tree closes the pipe so the loop ends and the batch is retried.
    last_output = [time.monotonic()]
    done = threading.Event()
    killed = threading.Event()  # Set only by the watchdog.
    threading.Thread(target=_watchdog, args=(proc, last_output, done, killed),
                     daemon=True).start()
    for line in proc.stdout or []:
        last_output[0] = time.monotonic()
        try:
            _handle_event(json.loads(line), bid, state, prog)
        except (json.JSONDecodeError, KeyError, TypeError):
            raw.append(line)  # Non-JSON output (build errors) kept for diagnosis.
    done.set()
    code = proc.wait()
    # Asked of the watchdog, not inferred from last_output: lines still buffered
    # in the pipe are drained after a kill and reset that clock.
    if killed.is_set():
        raw.append(f"{STALL_MARKER}: no output for {STALL_SECONDS}s, process tree killed\n")
    return code, "".join(raw)


def _watchdog(proc: subprocess.Popen, last_output: list[float],
              done: threading.Event, killed: threading.Event) -> None:
    """Kill the batch's process tree when it emits nothing for STALL_SECONDS."""
    while not done.wait(WATCH_POLL_SECONDS):
        if time.monotonic() - last_output[0] > STALL_SECONDS:
            # The whole tree: proc can be only a shell wrapper around flutter,
            # and any survivor would keep the output pipe open.
            # Flagged before the kill: the reader can reach end of output and
            # check the flag before the kill call returns.
            killed.set()
            process_tree.kill_and_confirm(proc, done)
            return


def _render(prog: Progress) -> str:
    """One status line: files done/total, percent, elapsed, running files."""
    with prog.lock:
        pct = 100 * prog.done_files // max(prog.total_files, 1)
        elapsed = format_elapsed(time.monotonic() - prog.start)
        cur = ", ".join(sorted(set(prog.running.values())))[:60]
        return (f"  [{prog.done_files}/{prog.total_files} files {pct}%] "
                f"{prog.tests_done} tests, {len(prog.failed)} failing, "
                f"{elapsed} | {cur}")


def run_files(project_dir: Path, files: list[str], workers: int) -> bool:
    """Run `files` in parallel batches with live progress; True if all pass."""
    # No files would mean a pool of zero workers, which raises. False, not True:
    # nothing ran, so the release step must not record the tests as passed.
    # (A delta with nothing to test is skipped earlier, in workflow.run_tests.)
    if not files:
        ui.print_error("No test files were selected, so no tests ran.")
        return False
    try:
        with run_lock.checkout_lock(project_dir):
            return _run_locked(project_dir, files, workers)
    except run_lock.CheckoutBusy as busy:
        # Reported as a failed run: none of the requested tests were executed.
        ui.print_error(str(busy))
        return False


def _run_locked(project_dir: Path, files: list[str], workers: int) -> bool:
    """Body of run_files, entered only while this runner holds the checkout."""
    # The first file is its own batch so the shared assets get built alone.
    batches = asset_prime.primed_batches(files, workers, make_batches)
    workers = min(workers, len(batches))
    stamp = datetime.now().strftime("%I:%M:%S %p")  # 12-hour clock per house rule.
    ui.print_info(f"Running {len(files)} test file(s) in {len(batches)} batch(es) "
                  f"with {workers} worker(s), started {stamp}")
    # Explains why only one file shows as running at the start.
    ui.print_info("The first batch runs alone to build the shared test assets")
    prog = Progress(total_files=len(files))
    # One slot per worker: no two running batches ever share a number.
    for slot in range(workers):
        prog.free_slots.put(slot)
    run_one = asset_prime.gate_on_first(
        lambda bid, batch: _run_batch(project_dir, bid, batch, prog))
    with ThreadPoolExecutor(max_workers=workers) as pool:
        # Submitted in order, which gate_on_first relies on.
        futs = [pool.submit(run_one, i, b) for i, b in enumerate(batches, 1)]
        while not all(f.done() for f in futs):
            print("\r" + _render(prog).ljust(78)[:140], end="", flush=True)
            time.sleep(0.5)
    print("\r" + _render(prog), flush=True)
    codes = [f.result() for f in futs]
    return _report(prog, codes)


def _report(prog: Progress, codes: list[int]) -> bool:
    """Print captured output for failing files; return overall success."""
    for file, chunks in prog.failed.items():
        ui.print_error(f"FAILED: {file}")
        print("\n".join(chunks))
    for raw in prog.raw_failures:
        ui.print_error("Test run error (no test result):")
        print(raw)
    # Printed whether or not the run passed; does not affect `ok`.
    retry_log.print_discarded(prog.discarded)
    ok = all(c == 0 for c in codes)
    if ok:
        ui.print_success(f"{prog.tests_done} tests passed in {prog.total_files} file(s)")
    return ok
