"""Abort / Retry / Ignore prompt shown whenever a publish step fails.

House rule: the publish script NEVER quits on a failure by itself. Every failure
(step returned False, raised, crashed, or was interrupted with Ctrl+C) is routed
through `ask_abort_retry_ignore`, the single place that talks to the operator.
"""

from __future__ import annotations

import sys
from enum import Enum

from . import ui

# Prompt text; the single source for the accepted letters.
PROMPT = "  [A]bort / [R]etry / [I]gnore ? "


class Choice(Enum):
    """The three answers the operator can give."""

    ABORT = "a"
    RETRY = "r"
    IGNORE = "i"


def _read_line() -> str | None:
    """Read one line from stdin; None when stdin is closed or Ctrl+C is pressed.

    WHY None instead of raising: callers treat "no operator available" as Abort,
    so EOF (piped/CI run) and Ctrl+C at the prompt both fail safe and visibly.
    """
    try:
        return input(PROMPT)
    except EOFError:
        ui.print_error("stdin closed (non-interactive run): defaulting to Abort.")
    except KeyboardInterrupt:
        print()
        ui.print_error("Ctrl+C at the prompt: defaulting to Abort.")
    return None


def _parse(answer: str) -> Choice | None:
    """Map a typed answer to a Choice; None when it is not a recognized letter.

    Only the first letter counts so "r", "R", "retry" and "r<Enter>" all work.
    """
    first = answer.strip().lower()[:1]
    for choice in Choice:
        if first == choice.value:
            return choice
    return None


def ask_abort_retry_ignore(step: str, detail: str) -> Choice:
    """Print the failure of `step` and loop until the operator picks A, R or I.

    Returns Choice.ABORT on EOF/Ctrl+C so a non-interactive run can never hang or
    silently continue past a failure.
    """
    ui.print_error(f"{step} FAILED: {detail}")
    if not sys.stdin or not sys.stdin.isatty():
        # WHY a notice: piped stdin may still hold answers, so we still try to
        # read; this only tells the operator why the run may abort immediately.
        ui.print_info("stdin is not a terminal; reading answers from it if any.")
    while True:
        answer = _read_line()
        if answer is None:
            # No operator reachable: Abort is the only safe default.
            return Choice.ABORT
        choice = _parse(answer)
        if choice is not None:
            return choice
        # Invalid input (including a bare Enter): ask again, never guess.
        ui.print_warning("Enter A (abort), R (retry) or I (ignore).")
