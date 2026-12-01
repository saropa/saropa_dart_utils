"""Run the VS Code extension publish IN PARALLEL with the pub.dev wait (publish.py).

Why: pub.dev is published by a GitHub Actions workflow that the tag push triggers;
STEP 14 then only polls (every 15s, up to 15 min). The Marketplace upload does not
depend on pub.dev, so it starts right after the tag push and runs while the poll
waits, instead of queueing behind it.

Tradeoff: the extension can go live BEFORE pub.dev finishes (or even if pub.dev
later fails). The two outcomes are independent and reported separately; neither
failure kills or abandons the other task.

Output: both tasks print concurrently. `LineSafeStdout` makes every printed line
atomic (no half-lines interleaved), and vsce output is prefixed `[ext]` with
elapsed time so it is distinguishable from STEP 14's own status lines.
"""

from __future__ import annotations

import subprocess
import sys
import threading
import time
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from . import constants
from . import extension
from . import ui
from .test_runner import format_elapsed

ExitCode = constants.ExitCode
PREFIX = "[ext]"
HEARTBEAT_SECONDS = 30  # vsce can be silent for a while; prove the task is alive.
RETRY_CMD = "python scripts/publish.py --extension-only"


def clock() -> str:
    """Wall-clock time on a 12-hour clock (house rule)."""
    return datetime.now().strftime("%I:%M:%S %p")


class LineSafeStdout:
    """stdout wrapper that emits only COMPLETE lines, atomically, under one lock.

    `print()` issues the text and the newline as separate writes, so two threads
    printing at once can splice one line into the middle of another. Buffering per
    thread until a newline and writing each full line under a lock removes that.
    """

    def __init__(self, inner) -> None:
        self._inner = inner
        self._lock = threading.Lock()
        self._local = threading.local()  # per-thread partial-line buffer

    def write(self, text: str) -> int:
        """Buffer `text`; emit every completed line atomically."""
        buf = getattr(self._local, "buf", "") + text
        # Everything up to the last newline is complete; the rest waits for more.
        head, sep, tail = buf.rpartition("\n")
        self._local.buf = tail
        if sep:
            with self._lock:
                self._inner.write(head + "\n")
                self._inner.flush()
        return len(text)

    def flush(self) -> None:
        """Flush the wrapped stream; partial lines stay buffered until completed."""
        with self._lock:
            self._inner.flush()

    def __getattr__(self, name: str):
        # Delegate encoding, isatty, etc. so callers treat this like a real stream.
        return getattr(self._inner, name)


@dataclass
class ExtensionResult:
    """Outcome of the background publish: exit code (-1 = could not start)."""

    code: int
    elapsed: float


class ExtensionJob:
    """Background `vsce publish` whose output streams with a `[ext]` prefix."""

    def __init__(self, argv: list[str] | None, cwd: Path, heartbeat: float = HEARTBEAT_SECONDS) -> None:
        self.argv = argv
        self.cwd = cwd
        self.heartbeat = heartbeat
        self.result: ExtensionResult | None = None
        self._thread: threading.Thread | None = None
        self._done = threading.Event()  # stops the heartbeat when the job ends
        self._start = 0.0

    def _say(self, text: str) -> None:
        """One prefixed line with elapsed time; print() goes through LineSafeStdout."""
        print(f"  {PREFIX} {format_elapsed(time.monotonic() - self._start)} | {text}")

    def _beat(self) -> None:
        """Print a liveness line every `heartbeat` seconds until the job finishes."""
        while not self._done.wait(self.heartbeat):
            self._say(f"still running ({clock()})")

    def _run(self) -> None:
        """Thread body: spawn, stream stdout, record the result. Never raises."""
        code = -1
        try:
            if self.argv is None:
                self._say("npx not found on PATH; install Node.js.")
            else:
                code = self._stream()
        except OSError as exc:
            # Spawn failure must not escape the thread or join() would see no result.
            self._say(f"could not start vsce: {exc}")
        finally:
            self.result = ExtensionResult(code, time.monotonic() - self._start)
            self._done.set()

    def _stream(self) -> int:
        """Run vsce, echoing each output line prefixed; return its exit code."""
        # stdin=DEVNULL: a vsce prompt would otherwise fight the main thread for the
        # console; with no stdin it fails fast instead of hanging invisibly.
        proc = subprocess.Popen(
            self.argv, cwd=self.cwd, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
            encoding="utf-8", errors="replace",
        )
        for line in proc.stdout or []:
            if line.strip():
                self._say(line.rstrip("\r\n"))
        return proc.wait()

    def start(self) -> None:
        """Begin the upload in the background and return immediately."""
        self._start = time.monotonic()
        print(f"  {PREFIX} started {clock()} (runs alongside the pub.dev wait)")
        # Non-daemon: the interpreter will not exit and abandon a half-done upload.
        self._thread = threading.Thread(target=self._run, daemon=False)
        self._thread.start()
        threading.Thread(target=self._beat, daemon=True).start()

    def join(self) -> ExtensionResult:
        """Block until the upload finishes; never abandons it."""
        assert self._thread is not None, "join() before start()"
        if self.result is None:
            print(f"  {PREFIX} waiting for the extension upload to finish...")
        self._thread.join()
        assert self.result is not None
        return self.result


def install_line_safe_stdout() -> None:
    """Replace sys.stdout with a LineSafeStdout (idempotent)."""
    if not isinstance(sys.stdout, LineSafeStdout):
        sys.stdout = LineSafeStdout(sys.stdout)


def confirm_extension(project_dir: Path, version: str) -> bool:
    """Up-front gate: lockstep re-check then the [y/N] prompt. True = publish later.

    Asked BEFORE the tag push so nothing prompts while the pub.dev poll runs.
    Default No: a Marketplace version cannot be reused once published.
    """
    problem = extension.check_version_lockstep(project_dir, version)
    if problem:
        ui.print_error(problem)
        return False
    ui.print_info(f"Will run `npx vsce publish` in extension/ for v{version}.")
    answer = input("  Publish the extension (alongside pub.dev)? [y/N]: ").strip().lower()
    if answer != "y":
        ui.print_warning(f"Extension will NOT be published. Publish later: {RETRY_CMD}")
        return False
    return True


def start_extension(project_dir: Path) -> ExtensionJob:
    """Create and start the background job (called right after the tag push)."""
    install_line_safe_stdout()
    job = ExtensionJob(extension.vsce_argv(), project_dir / "extension")
    job.start()
    return job


def report_extension(result: ExtensionResult, version: str) -> bool:
    """Print the extension outcome; True when it succeeded."""
    took = format_elapsed(result.elapsed)
    if result.code == 0:
        ui.print_success(f"{PREFIX} Extension v{version} published ({took}).")
        return True
    why = "npx missing / could not start" if result.code == -1 else f"vsce exit {result.code}"
    ui.print_error(f"{PREFIX} Extension publish FAILED ({why}, {took}).")
    ui.print_info("Check the Marketplace token: VSCE_PAT or `npx vsce login saropa` in extension/.")
    ui.print_warning(f"Retry only the extension: {RETRY_CMD}")
    return False


def finish_release(job: ExtensionJob | None, pub_code: int, version: str) -> int:
    """Join the background upload, report both outcomes, return the combined exit code.

    pub.dev failure wins the exit code (7) because it is the primary artifact; an
    extension-only failure returns EXTENSION_FAILED (11). Both are named in output.
    With no job (skipped/declined) the pub.dev code passes through unchanged.
    """
    if job is None:
        return pub_code
    print()
    ext_ok = report_extension(job.join(), version)
    pub_ok = pub_code == ExitCode.SUCCESS.value
    ui.print_colored("  Summary:", ui.Color.WHITE)
    for name, ok in (("pub.dev:  ", pub_ok), ("extension:", ext_ok)):
        ui.print_colored(
            f"    {name} {'OK' if ok else 'FAILED'}", ui.Color.GREEN if ok else ui.Color.RED
        )
    if not pub_ok:
        return pub_code
    return ExitCode.SUCCESS.value if ext_ok else ExitCode.EXTENSION_FAILED.value
