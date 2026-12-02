"""Step tracking for the release script (scripts/publish.py).

POLICY (house rule): the release script NEVER quits on a failure by itself. Every
failing step (False return, StepError, crash, Ctrl+C) goes through
`Report.attempt`, the ONE place that prompts [A]bort / [R]etry / [I]gnore
(step_prompt.py). Retry re-runs the step; Ignore records IGNORED and continues;
Abort records FAILED and raises `AbortRun`, which publish.py turns into a clean
summary. EOF on stdin defaults to Abort.

A step with a hard dependency on something that failed or was ignored is SKIPPED
(reason printed) unless the ignored step is listed in `ignore_safe` (cosmetic or
advisory steps whose absence cannot make a release wrong). The irreversible
release steps depend on every "gate" step having passed.

At the end `Report.print_summary` lists OK/WARN/IGNORED/FAILED/SKIPPED, each with
an exact re-run command, and `Report.exit_code` stays non-zero when anything
failed or was ignored.
"""

from __future__ import annotations

import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

from . import constants
from . import step_prompt
from . import ui

ExitCode = constants.ExitCode

OK = "OK"
FAILED = "FAILED"
SKIPPED = "SKIPPED"
WARN = "WARN"  # ran, found advisory issues, did not fail the run
IGNORED = "IGNORED"  # failed, operator chose Ignore; still counts against exit code


class StepError(Exception):
    """A step failed for a known reason; the message becomes the recorded detail."""


class AbortRun(Exception):
    """Operator chose Abort; publish.py catches it and prints the summary."""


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
    # Steps whose IGNORED status still satisfies dependents (safe to proceed past).
    ignore_safe: frozenset[str] = frozenset()
    # Set when the operator aborted; shown in the summary.
    aborted_at: str = ""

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
        """True when `name` satisfies a dependency.

        OK/WARN always do. IGNORED does only for names in `ignore_safe`; for every
        other step the dependents stay skipped because proceeding could ship a
        broken release.
        """
        for r in self.records:
            if r.name != name:
                continue
            if r.status in (OK, WARN):
                return True
            # Ignored failure: only advisory/cosmetic steps may be passed over.
            if r.status == IGNORED and name in self.ignore_safe:
                return True
        return False

    def failed(self, *names: str) -> list[str]:
        """Names among `names` (or ALL when none given) FAILED or IGNORED."""
        return [r.name for r in self.records
                if r.status in (FAILED, IGNORED) and (not names or r.name in names)]

    def _try(self, fn: Callable[[], bool], fail_detail: str) -> str:
        """Run `fn` once; return "" on success, else the failure detail.

        WHY every exception is caught: an unexpected crash (missing tool, parse
        error) must reach the Abort/Retry/Ignore prompt, never kill the script.
        KeyboardInterrupt is included so Ctrl+C inside a step offers the prompt.
        """
        try:
            return "" if bool(fn()) else fail_detail
        except StepError as exc:
            # Known, already-explained failure: record the reason verbatim.
            return str(exc) or fail_detail
        except KeyboardInterrupt:
            return "interrupted (Ctrl+C)"
        except Exception as exc:  # noqa: BLE001 - any crash goes to the prompt
            return f"crashed: {type(exc).__name__}: {exc}"

    def attempt(self, name: str, fn: Callable[[], bool], code: ExitCode, rerun: str,
                fail_detail: str = "step reported failure") -> bool:
        """Run `fn` under the central Abort/Retry/Ignore loop; True only on success.

        Success is NOT recorded here (callers record OK/WARN themselves). A
        failure is recorded as IGNORED (returns False) or as FAILED + AbortRun.
        """
        while True:
            detail = self._try(fn, fail_detail)
            if not detail:
                return True
            choice = step_prompt.ask_abort_retry_ignore(name, detail)
            if choice is step_prompt.Choice.RETRY:
                # Loop again: re-run the same step from scratch.
                ui.print_info(f"Retrying {name}...")
                continue
            if choice is step_prompt.Choice.IGNORE:
                # Say plainly whether dependents will still be skipped.
                note = "" if name in self.ignore_safe else " (dependent steps stay skipped)"
                ui.print_warning(f"Ignoring {name}{note}.")
                self.add(name, IGNORED, detail, rerun, code.value)
                return False
            # Abort: record the failure, then unwind to publish.py's summary.
            self.add(name, FAILED, detail, rerun, code.value)
            self.aborted_at = name
            raise AbortRun(name)

    def run(self, name: str, fn: Callable[[], bool], code: ExitCode, rerun: str,
            fail_detail: str = "step reported failure") -> bool:
        """Run `fn` as a step (with the prompt loop); record OK and return True."""
        if self.attempt(name, fn, code, rerun, fail_detail):
            self.add(name, OK)
            return True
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
        self.skip(name, "depends on failed/ignored/skipped step(s): " + ", ".join(bad), rerun)
        return False

    def exit_code(self) -> int:
        """Non-zero when anything FAILED or was IGNORED.

        pub.dev failure (7) wins because it is the primary artifact; otherwise the
        first failure in run order supplies the code.
        """
        # Ignored steps count: ignoring a failure must not turn the run green.
        failures = [r for r in self.records if r.status in (FAILED, IGNORED)]
        if not failures:
            return ExitCode.SUCCESS.value
        for rec in failures:
            if rec.code == ExitCode.PUBLISH_FAILED.value:
                return rec.code
        return failures[0].code or ExitCode.VALIDATION_FAILED.value

    def print_summary(self) -> None:
        """Print every step's outcome, then exact re-run commands for the rest."""
        ui.print_header("RELEASE SUMMARY")
        colors = {OK: ui.Color.GREEN, WARN: ui.Color.YELLOW, IGNORED: ui.Color.YELLOW,
                  FAILED: ui.Color.RED, SKIPPED: ui.Color.YELLOW}
        for rec in self.records:
            tail = f" - {rec.detail}" if rec.detail else ""
            ui.print_colored(f"    {rec.status:<8} {rec.name}{tail}", colors[rec.status])
        # Abort leaves later steps unrecorded; say so instead of implying success.
        if self.aborted_at:
            ui.print_error(f"Run ABORTED by the operator at step '{self.aborted_at}'; "
                           "later steps did not run.")
        for note in self.notes:
            ui.print_colored(f"    {note}", ui.Color.CYAN)
        todo = [r for r in self.records
                if r.status in (FAILED, IGNORED, SKIPPED) and r.rerun]
        if todo:
            print()
            ui.print_colored("  Re-run commands:", ui.Color.WHITE)
            for rec in todo:
                ui.print_colored(f"    [{rec.name}] {rec.rerun}", ui.Color.CYAN)
        print()
        nfail = len(self.failed())
        if nfail:
            ui.print_error(f"{nfail} step(s) FAILED or IGNORED; exit code {self.exit_code()}.")
        else:
            ui.print_success("No step failed or was ignored.")
