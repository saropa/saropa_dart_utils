#!/usr/bin/env python3
"""
Publish saropa_dart_utils package to pub.dev and create GitHub release.

This script automates the complete release workflow for a Dart/Flutter package.

  NEVER QUITS ON A FAILURE: whenever any step fails (false return, error, crash,
  Ctrl+C) the script prints the failure and asks [A]bort / [R]etry / [I]gnore
  (scripts/modules/step_prompt.py, wired once in Report.attempt). Retry re-runs
  the step; Ignore records it as IGNORED and continues; Abort ends the run
  cleanly with the summary. EOF on stdin (non-interactive) defaults to Abort.
  Steps that depend on a failed or ignored step are SKIPPED (reason printed),
  except that ignoring an advisory step (capabilities-index, working-tree, audit,
  docs) still lets dependents run; ignoring anything else keeps dependents
  skipped. A final summary lists OK/WARN/IGNORED/FAILED/SKIPPED with exact
  re-run commands. The exit code is non-zero when anything failed or was ignored.

  Default mode = audit + full release workflow. Use --audit-only to run only the
  audit, or --skip-audit to skip it.

  Audit phase - runs BEFORE the publish steps to alert on quality issues. Every
  check's full results are written to the report (the log); the top 10 of each
  category are echoed to the terminal:
    - Code coverage: methods by unit test count (color-coded bar chart)
    - Analyzer: error / warning / info messages
    - Multiline doc headers per method
    - Inline code comments per method (branches / loops / variables)
    - Per-parameter unit test coverage (tests vs. parameter count)
    - Recursion and bad practices (empty catch, etc.)
    - Try/catch usage per method
    - Duplicate Dart class names
    - Other quality checks (file length, params, TODO, exports, etc.)
    - Report written to reports/yyyymmdd/yyyymmdd_HHMMSS_publish_audit.txt
    - Findings are advisory (WARN, release continues); --strict-audit makes
      them a failure that skips the release steps

  Pre-checks (before the verification steps):
    - Syncs the version files (pubspec.yaml, extension/package.json and the
      root version fields of extension/package-lock.json) UP to the release
      version: the highest of CHANGELOG.md's top release entry and those files
      (semver order). Nothing is ever downgraded; each changed file is printed
      and the release commit includes it. Fails when CHANGELOG.md has no top
      entry for that version, or it is a pre-release. --audit-only writes none
      of these.
    - If CHANGELOG.md has an [Unreleased] section, resolves it:
      - If current version already has notes: automatic bump (--bump, default
        patch; the decision is printed)
      - If no versioned section yet: converts [Unreleased] to version header
    - Strips a "- Unreleased" placeholder off the current version's header
      (e.g. "## [1.1.1] - Unreleased" -> "## [1.1.1]") so the placeholder
      never reaches pub.dev
    - Requires the release section to open with a plain-language intro line and
      pins its "[log]" link to the proposed version's saropa.com anchor; a
      missing intro FAILS the changelog-intro step and skips the release steps
      (--allow-missing-intro downgrades it to a warning)
    - Moves links for older majors (CHANGELOG.md, CHANGELOG_HISTORY.md) to
      their saropa.com "N.x/" pages
    - Fails the tag-not-on-remote step if the version tag already exists

  Steps (names as shown in the final summary):
    prerequisites         flutter, git, gh auth, publish workflow
    working-tree          reports uncommitted changes (included in the release commit)
    remote-sync           local branch must not be behind the remote
    capabilities-index    regenerates CAPABILITIES.md (non-fatal)
    format                dart format
    tests                 delta-only, parallel, live progress (see --full-tests)
    analysis              flutter analyze (errors and warnings fail)
    changelog-notes       CHANGELOG has release notes for the version
    example-constraints   raises constraints in example/pubspec.yaml that are
                          behind the root pubspec (shared dependencies; never
                          lowers); the release commit includes the change
    dependency-notes      fails when a runtime dependency changed since the
                          previous v* tag and the release's CHANGELOG section has
                          no line with its name and new version (backticked name
                          for a removal or an sdk/git/path change)
    docs                  dart doc (skipped when inputs unchanged; see --full-docs)
    pre-publish-validation  flutter pub publish --dry-run
    extension-lockstep    syncs lagging version files; fails if one is ahead
    extension-package     `npx vsce package --out <vsix>` (see below)
    git-commit-push, git-tag, pubdev-trigger, github-release
    extension-publish     `npx vsce publish --packagePath <vsix>`
    pubdev-verify         polls pub.dev until it serves the new version

  EXTENSION / VSIX: the Saropa Utils VS Code extension is built to ONE stable
  path, extension/saropa-utils-<version>.vsix (absolute path printed during the
  run and again in the final summary; gitignored via `*.vsix`). The release
  publishes THAT exact file with `npx vsce publish --packagePath <vsix>`, in the
  background in parallel with the pub.dev wait once the tag is pushed (output
  prefixed `[ext]`). No confirmation prompt: it publishes unless
  --skip-extension. TRADEOFF: the extension may go live before pub.dev finishes,
  or even if pub.dev later fails. Root README.md/CHANGELOG.md are copied into
  extension/ by vscode:prepublish with untrusted-host SVG images dropped (vsce
  rejects them) - scripts/modules/extension.py. Needs Node/npx and a Marketplace
  token (VSCE_PAT or a prior `npx vsce login saropa`).

SKIP POLICY (what is skipped when something fails):
  - version (pubspec/CHANGELOG unresolvable) skips every version-dependent step.
  - GATE steps: version, changelog-intro, tag-not-on-remote, prerequisites,
    remote-sync, format, tests, analysis, changelog-notes, example-constraints,
    dependency-notes, docs, pre-publish-validation (+ audit with
    --strict-audit). If ANY gate failed,
    git-commit-push is skipped, which in turn skips git-tag, pubdev-trigger,
    github-release, pubdev-verify and extension-publish.
  - extension-lockstep failure skips extension-package; extension-package
    failure skips extension-publish. extension-package does NOT depend on the
    gates (it is independent); only extension-publish does.
  - Independent steps (format, tests, analysis, docs, extension-package, ...)
    always run even when another step failed.

Version:   3.1
Author:    Saropa
Copyright: (c) 2025 Saropa

Usage:
    python scripts/publish.py

Flags:
    --skip-extension   Publish the Dart package only; no extension steps.
    --extension-only   Skip all pub.dev steps; build the .vsix and publish just
                       the extension (use to retry after exit 11). Syncs the
                       version files first, but makes no commit.
    --audit-only       Run the audit, write the report, exit.
    --skip-audit       Skip the audit phase.
    --strict-audit     Audit findings fail the audit step (skips release steps).
    --bump KIND        patch|minor|major for an [Unreleased] CHANGELOG section
                       beyond the current version (default patch).
    --allow-missing-intro  Missing CHANGELOG intro/log link only warns.
    --full-tests       Step tests runs the whole suite. Default is delta-only:
                       tests mapped from files changed since the latest v* tag
                       (plus uncommitted), falling back to the full suite when
                       pubspec/analysis_options/test helpers/barrel change or a
                       changed lib file maps to no test.
    --full-docs        docs always runs `dart doc`. Default skips it when the
                       fingerprint of lib/**/*.dart, README/CHANGELOG, pubspec,
                       dartdoc/analysis options, doc/ assets and the Dart SDK
                       version matches the last successful run and doc/api exists.
    --test-workers N   Parallel `flutter test` batches (default min(cpus, 4);
                       the Dart toolchain is CPU-bound, so keep it modest).

Exit Codes:
    0 - Success
    1 - Prerequisites failed
    2 - Working tree / remote sync failed
    3 - Tests failed
    4 - Analysis failed
    5 - Changelog / version validation failed
    6 - Format, docs, pre-publish validation or tag check failed
    7 - Publish failed (pub.dev; wins when other steps failed too)
    8 - Git operations or GitHub release failed
    9 - Interrupted (Ctrl+C) between steps
    10 - --strict-audit and the audit had findings
    11 - Extension package/publish failed (re-run with --extension-only)
    Several failures: pub.dev (7) wins, otherwise the first failure's code.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from modules import constants
from modules import release_flow
from modules import release_report
from modules import ui

SCRIPT_VERSION = constants.SCRIPT_VERSION
ExitCode = constants.ExitCode


def parse_args() -> argparse.Namespace:
    """Parse CLI flags. Every former prompt is now a flag or an automatic rule."""
    parser = argparse.ArgumentParser(
        description=(
            "Publish saropa_dart_utils to pub.dev and the Saropa Utils extension. "
            "A failing step prompts Abort/Retry/Ignore (EOF on stdin aborts); "
            "dependent steps of a failed/ignored step are skipped, and a final "
            "summary lists re-run commands. The extension is built to one .vsix path and that "
            "file is published, in parallel with the pub.dev wait."
        )
    )
    add = parser.add_argument
    add("--skip-extension", action="store_true",
        help="publish the Dart package only; no extension steps")
    add("--extension-only", action="store_true",
        help="skip pub.dev steps; build the .vsix and publish only the extension")
    add("--audit-only", action="store_true",
        help="run the audit, write the report, exit")
    add("--skip-audit", action="store_true", help="skip the audit phase")
    add("--strict-audit", action="store_true",
        help="audit findings fail the audit step and skip the release steps")
    add("--bump", choices=("patch", "minor", "major"), default="patch",
        help="bump kind for an [Unreleased] section beyond the current version")
    add("--allow-missing-intro", action="store_true",
        help="a missing CHANGELOG intro/log link only warns instead of failing")
    add("--full-tests", action="store_true",
        help="run the whole test suite instead of only tests affected since the last release")
    add("--full-docs", action="store_true",
        help="always run dart doc instead of skipping when no doc input changed")
    add("--test-workers", type=int, default=None, metavar="N",
        help="parallel flutter test batches (default: min(cpu_count, 4))")
    return parser.parse_args()


def _extension_only(project_dir: Path, rep: release_report.Report) -> None:
    """Retry path: pub.dev is already done; package and publish the extension."""
    state: dict[str, str] = {}

    def read() -> bool:
        # Same sync as the full release, so a lagging file never blocks a retry.
        state["v"] = release_flow.sync_release_version(project_dir)
        return True

    rerun = rep.script_cmd("--extension-only")
    if rep.run(release_flow.VERSION, read, ExitCode.CHANGELOG_FAILED, rerun):
        release_flow.run_extension_only(project_dir, state["v"], rep)
    else:
        rep.skip(release_flow.EXT_PACK, "no valid version (see 'version' failure)", rerun)


def main() -> int:
    """Main entry point; returns the summary-derived exit code."""
    args = parse_args()
    if args.skip_extension and args.extension_only:
        print("--skip-extension and --extension-only are mutually exclusive.")
        return ExitCode.VALIDATION_FAILED.value
    ui.enable_ansi_support()
    ui.show_saropa_logo()
    ui.print_colored(
        f"  Saropa Dart Utils publisher script v{SCRIPT_VERSION} "
        "(failures prompt Abort/Retry/Ignore)",
        ui.Color.MAGENTA,
    )
    project_dir = Path(__file__).resolve().parent.parent
    rep = release_report.Report(ignore_safe=release_flow.IGNORE_SAFE)
    _run_mode(args, project_dir, rep)
    # WHY one summary for every mode and every exit path (done, aborted, crashed):
    # the operator always gets the same OK/FAILED/IGNORED/SKIPPED list, re-run
    # commands and exit code.
    rep.print_summary()
    return rep.exit_code()


def _run_mode(args: argparse.Namespace, project_dir: Path,
              rep: release_report.Report) -> None:
    """Run the selected mode; Abort and stray crashes end here, never the process."""
    try:
        if args.audit_only:
            release_flow.run_audit_step(project_dir, rep, args.strict_audit)
        elif args.extension_only:
            _extension_only(project_dir, rep)
        else:
            release_flow.run_release(project_dir, args, rep)
    except release_report.AbortRun:
        # Operator chose Abort: the failing step is already recorded as FAILED.
        ui.print_warning("Aborted by the operator; printing the summary.")
    except KeyboardInterrupt:
        # Ctrl+C between steps (not inside one): treat exactly like Abort.
        rep.add("run", release_report.FAILED, "interrupted (Ctrl+C) between steps",
                rep.script_cmd(), ExitCode.USER_CANCELLED.value)
        rep.aborted_at = "run"
    except Exception as exc:  # noqa: BLE001 - glue-code crash outside any step
        # Not retryable (no single step to re-run): record, then summarize.
        ui.print_error(f"Unexpected crash outside a step: {type(exc).__name__}: {exc}")
        rep.add("run", release_report.FAILED, f"crashed: {type(exc).__name__}: {exc}",
                rep.script_cmd(), ExitCode.VALIDATION_FAILED.value)
        rep.aborted_at = "run"


if __name__ == "__main__":
    sys.exit(main())
