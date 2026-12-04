"""Kill a process together with its descendants, on Windows and POSIX.

Used by the test runner's stall watchdog. On POSIX the tree is read from `ps`
instead of starting flutter in its own process group, which would stop Ctrl+C
in the terminal from reaching it. A descendant whose parent already exited is
no longer part of the tree and is not found.
"""

from __future__ import annotations

import os
import signal
import subprocess
import threading

from . import platform as platform_mod
from . import ui

TOOL_TIMEOUT = 30  # A hung ps or taskkill must not hang the watchdog too.
# How long the output pipe may stay open after a kill before the operator is told.
KILL_GRACE_SECONDS = 15


def descendants(root: int, ps_output: str) -> list[int]:
    """All process ids below `root`, from `pid ppid` lines."""
    children: dict[int, list[int]] = {}
    for line in ps_output.splitlines():
        parts = line.split()
        # Skips blank or unexpected lines instead of failing the whole kill.
        if len(parts) == 2 and all(p.isdigit() for p in parts):
            children.setdefault(int(parts[1]), []).append(int(parts[0]))
    found: list[int] = []
    pending = [root]
    while pending:
        # pop (not get) visits each parent once, so a cycle cannot loop.
        for child in children.pop(pending.pop(), []):
            found.append(child)
            pending.append(child)
    return found


def _kill_windows(pid: int) -> None:
    """Kill the tree with taskkill; /T includes children of the shell wrapper."""
    subprocess.run(["taskkill", "/T", "/F", "/PID", str(pid)],
                   capture_output=True, check=True, timeout=TOOL_TIMEOUT)


def _kill_posix(pid: int) -> None:
    """Kill `pid` and every descendant listed by ps."""
    listing = subprocess.run(["ps", "-A", "-o", "pid=", "-o", "ppid="],
                             capture_output=True, text=True, check=True,
                             timeout=TOOL_TIMEOUT).stdout
    # SIGKILL is missing from the Windows signal module, where tests mock this.
    force = getattr(signal, "SIGKILL", signal.SIGTERM)
    # Listed before any kill: a dead parent's children move to another parent.
    for target in [pid, *descendants(pid, listing)]:
        try:
            os.kill(target, force)
        except ProcessLookupError:
            pass  # Already gone, which is the goal.


def kill_and_confirm(proc: subprocess.Popen, done: threading.Event) -> None:
    """Kill the tree, then report if the run's output still has not ended."""
    kill_tree(proc)
    # A kill can "succeed" and still leave an orphan (its parent already gone, so
    # not in the tree) holding the pipe, which keeps the run waiting in silence.
    if not done.wait(KILL_GRACE_SECONDS):
        ui.print_error(
            f"PID {proc.pid} was killed, but its output is still open after "
            f"{KILL_GRACE_SECONDS}s: a surviving flutter or dart process holds it. "
            "Stop the remaining flutter processes by hand; the run then continues.")


def kill_tree(proc: subprocess.Popen) -> None:
    """Kill `proc` and its descendants; report loudly if only `proc` could be."""
    try:
        if platform_mod.is_windows():
            _kill_windows(proc.pid)
        else:
            _kill_posix(proc.pid)
    except (OSError, subprocess.SubprocessError) as err:
        # A surviving child keeps the output pipe open and the run waiting, so
        # the operator has to be told what to do.
        ui.print_error(f"Could not kill the process tree of PID {proc.pid}: {err}. "
                       "Killing that process only; if the run stays stuck, stop "
                       "the remaining flutter processes by hand.")
        proc.kill()
