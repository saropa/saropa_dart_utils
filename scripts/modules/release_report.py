"""Non-interactive step tracking for the release script (scripts/publish.py).

POLICY (house rule, no exceptions): the release script NEVER stops to ask. There
is no input(), no [y/N], no retry/abort/ignore menu. Every decision is made
automatically, printed with its reason, and the run CONTINUES.

A failing step is RECORDED, never fatal to the whole run. Every independent step
still executes. A step with a hard dependency on something that failed is SKIPPED
(with the reason printed and kept for the summary) rather than attempted. The
irreversible release steps (commit/push, tag, pub.dev, GitHub release, Marketplace
publish) depend on every "gate" step (tests, analysis, ...) having passed.

At the end `Report.print_summary` lists what succeeded, failed and was skipped,
each with an exact re-run command, and `Report.exit_code` stays non-zero when
anything failed.
"""

from __future__ import annotations

import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

from . import constants
from . import ui

ExitCode = constants.ExitCode

OK = "OK"
FAILED = "FAILED"
SKIPPED = "SKIPPED"
WARN = "WARN"  # ran, found advisory issues, did not fail the run


class StepError(Exception):
    """A step failed for a known reason; the message becomes the recorded detail."""


@dataclass
class StepRecord:
    """One line of the final summary."""

    name: str
    status: str
    detail: str = ""  # failure reason or skip reason
    rerun: str = ""  # exact command that re-runs just this concern
    code: int = 0  # exit code this step contributes when it FAILED


@dataclass
class Report:
    """Collects step outcomes and derives dependency gates and the exit code."""

    records: list[StepRecord] = field(default_factory=list)
    # Extra lines shown under the summary (e.g. the absolute .vsix path).
    notes: list[str] = field(default_factory=list)

    def script_cmd(self, *flags: str) -> str:
        """Exact, copy-pasteable command to re-run this script with `flags`.

        Built from sys.executable and the script's absolute path so it works from
        any working directory (house rule: absolute paths in user-facing commands).
        """
        script = Path(sys.argv[0]).resolve()
        return " ".join([f'"{sys.executable}"', f'"{script}"', *flags])

    def add(self, name: str, status: str, detail: str = "", rerun: str = "",
            code: int = 0) -> None:
        """Append a record and echo it so the log reads top to bottom."""
        self.records.append(StepRecord(name, status, detail, rerun, code))

    def ok(self, name: str) -> bool:
        """True when `name` ran and finished OK or WARN (WARN never blocks)."""
        return any(r.name == name and r.status in (OK, WARN) for r in self.records)

    def failed(self, *names: str) -> list[str]:
        """Names among `names` (or ALL when none given) whose status is FAILED."""
        return [r.name for r in self.records
                if r.status == FAILED and (not names or r.name in names)]

    def run(self, name: str, fn: Callable[[], bool], code: ExitCode, rerun: str,
            fail_detail: str = "step reported failure") -> bool:
        """Run `fn` as an independent step; record and return True on success.

        WHY exceptions are caught: an unexpected crash in one step (a missing
        tool, a parse error) must not abort the run and hide every other result.
        It is recorded as that step's failure instead.
        """
        try:
            passed = bool(fn())
            detail = fail_detail
        except StepError as exc:
            # Known, already-explained failure: record the reason verbatim.
            passed, detail = False, str(exc)
        except Exception as exc:  # noqa: BLE001 - any crash is a recorded failure
            passed = False
            detail = f"crashed: {type(exc).__name__}: {exc}"
        if passed:
            self.add(name, OK)
            return True
        ui.print_error(f"{name} FAILED ({detail}); continuing with independent steps.")
        self.add(name, FAILED, detail, rerun, code.value)
        return False

    def skip(self, name: str, why: str, rerun: str = "") -> None:
        """Record and announce a skipped dependent step with the reason."""
        ui.print_warning(f"SKIPPED {name}: {why}")
        self.add(name, SKIPPED, why, rerun)

    def gate(self, name: str, requires: list[str], rerun: str = "") -> bool:
        """True when every step in `requires` is OK/WARN; otherwise skip `name`.

        WHY a single helper: every dependent step states its dependencies in one
        place and the skip message names exactly which prerequisite failed or was
        itself skipped.
        """
        bad = [r for r in requires if not self.ok(r)]
        if not bad:
            return True
        self.skip(name, "depends on failed/skipped step(s): " + ", ".join(bad), rerun)
        return False

    def exit_code(self) -> int:
        """Non-zero when anything FAILED.

        pub.dev failure (7) wins because it is the primary artifact; otherwise the
        first failure in run order supplies the code.
        """
        failures = [r for r in self.records if r.status == FAILED]
        if not failures:
            return ExitCode.SUCCESS.value
        for rec in failures:
            if rec.code == ExitCode.PUBLISH_FAILED.value:
                return rec.code
        return failures[0].code or ExitCode.VALIDATION_FAILED.value

    def print_summary(self) -> None:
        """Print every step's outcome, then exact re-run commands for the rest."""
        ui.print_header("RELEASE SUMMARY")
        colors = {OK: ui.Color.GREEN, WARN: ui.Color.YELLOW,
                  FAILED: ui.Color.RED, SKIPPED: ui.Color.YELLOW}
        for rec in self.records:
            tail = f" - {rec.detail}" if rec.detail else ""
            ui.print_colored(f"    {rec.status:<8} {rec.name}{tail}", colors[rec.status])
        for note in self.notes:
            ui.print_colored(f"    {note}", ui.Color.CYAN)
        todo = [r for r in self.records if r.status in (FAILED, SKIPPED) and r.rerun]
        if todo:
            print()
            ui.print_colored("  Re-run commands:", ui.Color.WHITE)
            for rec in todo:
                ui.print_colored(f"    [{rec.name}] {rec.rerun}", ui.Color.CYAN)
        print()
        nfail = len(self.failed())
        if nfail:
            ui.print_error(f"{nfail} step(s) FAILED; exit code {self.exit_code()}.")
        else:
            ui.print_success("No step failed.")
