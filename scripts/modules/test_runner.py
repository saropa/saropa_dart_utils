"""Parallel `flutter test` runner with live progress (STEP 5 of publish.py).

Why: one blocking `flutter test` over 450+ files prints nothing until the end.
Here the selected files are split into batches run by a small worker pool, each
batch a `flutter test --no-pub --reporter json` subprocess whose events feed a
shared progress line (files done, percent, elapsed, running files, failures).
Concurrent processes share build/, so each one gets its own kernel cache file
(see SLOT_DEFINE).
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

from . import platform as platform_mod
from . import ui

MAX_DEFAULT_WORKERS = 4  # Dart toolchain is CPU-bound; more workers do not help.
MAX_BATCH_FILES = 10  # Cap so progress advances in small steps.
LOCK_MARKERS = ("being used by another process", "PathAccessException")
# Silence longer than this means a hung batch (slowest legit file emits within
# seconds); see _watchdog. Single source of truth for the stall limit.
STALL_SECONDS = 240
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
        state["text"].setdefault(ev["testID"], []).append(
            ev.get("error") or ev.get("message") or ""
        )
        if kind == "error":
            state["text"][ev["testID"]].append(ev.get("stackTrace", ""))
    elif kind == "testDone" and not ev.get("hidden"):
        _finish_test(ev, state, prog)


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
        if ev.get("result") in ("failure", "error"):
            body = "\n".join(state["text"].get(ev["testID"], []))
            prog.failed.setdefault(file, []).append(f"--- {name}\n{body}")
            print(f"\r{' ' * 78}\r  FAIL  {file}: {name}", flush=True)


def _run_batch(project_dir: Path, bid: int, files: list[str], prog: Progress) -> int:
    """Run one batch (retrying once on a Flutter cache lock); return exit code."""
    # Never blocks: there are as many slots as pool workers. The batch id would
    # not do, because two batches with the same id modulo workers can overlap.
    slot = prog.free_slots.get()
    try:
        for attempt in (1, 2):
            code, raw = _spawn(project_dir, bid, _flutter_cmd(slot, files), prog)
            # Cache-lock clashes and watchdog kills are both transient: retry once.
            retryable = STALL_MARKER in raw or any(m in raw for m in LOCK_MARKERS)
            if code == 0 or not retryable or attempt == 2:
                break
            time.sleep(5)  # Let the lock holder / killed tree release before retrying.
    finally:
        # Returned even on an exception, so a later batch is not left waiting.
        prog.free_slots.put(slot)
    with prog.lock:
        prog.done_files += len(files)
        prog.running.pop(bid, None)
        # Exit != 0 with no recorded test failure = compile/launch error: keep raw.
        if code != 0 and not any(f in prog.failed for f in _tails(files)):
            prog.raw_failures.append(f"batch {bid} ({', '.join(files)}):\n{raw}")
    return code


def _tails(files: list[str]) -> list[str]:
    """Batch file paths in the form suite events report them."""
    return [f.replace("\\", "/") for f in files]


def _flutter_cmd(slot: int, files: list[str]) -> list[str]:
    """Build the `flutter test` command for the batch running in `slot`."""
    # Slots are reused across batches, so each cache file stays warm.
    return ["flutter", "test", "--no-pub", "--reporter", "json",
            f"--dart-define={SLOT_DEFINE}={slot}", *files]


def _spawn(project_dir: Path, bid: int, cmd: list[str], prog: Progress) -> tuple[int, str]:
    """Start one batch's flutter test command and stream its json events."""
    state: dict = {"suites": {}, "tests": {}, "text": {}}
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
    threading.Thread(target=_watchdog, args=(proc, last_output, done), daemon=True).start()
    for line in proc.stdout or []:
        last_output[0] = time.monotonic()
        try:
            _handle_event(json.loads(line), bid, state, prog)
        except (json.JSONDecodeError, KeyError, TypeError):
            raw.append(line)  # Non-JSON output (build errors) kept for diagnosis.
    done.set()
    code = proc.wait()
    if time.monotonic() - last_output[0] > STALL_SECONDS:
        raw.append(f"{STALL_MARKER}: no output for {STALL_SECONDS}s, process tree killed\n")
    return code, "".join(raw)


def _watchdog(proc: subprocess.Popen, last_output: list[float], done: threading.Event) -> None:
    """Kill the batch's process tree when it emits nothing for STALL_SECONDS."""
    while not done.wait(5):
        if time.monotonic() - last_output[0] > STALL_SECONDS:
            # /T kills children too: with shell=True proc is only the wrapper.
            subprocess.run(["taskkill", "/T", "/F", "/PID", str(proc.pid)],
                           capture_output=True, check=False)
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
    batches = make_batches(files, workers)
    workers = min(workers, len(batches))
    stamp = datetime.now().strftime("%I:%M:%S %p")  # 12-hour clock per house rule.
    ui.print_info(f"Running {len(files)} test file(s) in {len(batches)} batch(es) "
                  f"with {workers} worker(s), started {stamp}")
    prog = Progress(total_files=len(files))
    # One slot per worker: no two running batches ever share a number.
    for slot in range(workers):
        prog.free_slots.put(slot)
    with ThreadPoolExecutor(max_workers=workers) as pool:
        futs = [pool.submit(_run_batch, project_dir, i, b, prog) for i, b in enumerate(batches, 1)]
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
    ok = all(c == 0 for c in codes)
    if ok:
        ui.print_success(f"{prog.tests_done} tests passed in {prog.total_files} file(s)")
    return ok
