"""Keep what a retried batch attempt produced, so a retry never hides a failure.

The retry takes a discarded attempt out of the totals (test_runner._retract).
A real or flaky failure in that attempt may have nothing to do with what
triggered the retry, and the rerun can pass. Its output is therefore recorded
here and printed with the final report, without failing the run.
"""

from __future__ import annotations

from . import ui


def describe(header: str, failures: list[tuple[str, str]], raw: str) -> str:
    """Format one discarded attempt: header, its failed tests, its raw output."""
    parts = [header]
    # Each chunk already starts with the test name; the file is added above it.
    parts += [f"{file}\n{chunk}" for file, chunk in failures]
    if raw.strip():
        parts.append(f"raw output:\n{raw.rstrip()}")
    # Says so explicitly, so an empty entry does not read as lost output.
    if len(parts) == 1:
        parts.append("(no failed test and no raw output captured)")
    return "\n".join(parts)


def print_discarded(entries: list[str]) -> None:
    """Print every discarded attempt as a warning; none of them fails the run."""
    for entry in entries:
        ui.print_warning("Failed on first attempt (not counted in the result):")
        print(entry)
