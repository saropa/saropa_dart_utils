"""The release pipeline driven by scripts/publish.py.

Every function here either returns normally or raises `StepError`; nothing prompts
or exits the process directly. Every step runs through `Report.run`/`attempt`
(release_report.py), the one place that shows the Abort/Retry/Ignore prompt,
records each outcome and decides which dependent steps to skip.

Step names (used as dependency keys) are the NAME_* constants below.
"""

from __future__ import annotations

import re
import subprocess
import webbrowser
from pathlib import Path
from typing import Any

from . import audit
from . import constants
from . import dependency_sync
from . import extension
from . import parallel_extension
from . import platform as platform_mod
from . import release_manifest
from . import ui
from . import version_changelog as vc
from . import version_sync
from . import workflow
from .release_report import Report, StepError, WARN

ExitCode = constants.ExitCode

# Step names (dependency keys).
VERSION = "version"
INTRO = "changelog-intro"
LOCKSTEP = "extension-lockstep"
TAG_FREE = "tag-not-on-remote"
AUDIT = "audit"
PREREQ = "prerequisites"
TREE = "working-tree"
SYNC = "remote-sync"
CAPS = "capabilities-index"
FORMAT = "format"
TESTS = "tests"
ANALYSIS = "analysis"
NOTES = "changelog-notes"
DOCS = "docs"
DRYRUN = "pre-publish-validation"
EXT_PACK = "extension-package"
COMMIT = "git-commit-push"
TAG = "git-tag"
TRIGGER = "pubdev-trigger"
EXT_PUB = "extension-publish"
GH_REL = "github-release"
VERIFY = "pubdev-verify"
CONTEXT = "release-context"
LINKS = "changelog-links"
EXAMPLE = "example-constraints"
DEP_NOTES = "dependency-notes"

# Steps whose failure blocks every irreversible release step (commit/push, tag,
# pub.dev, GitHub release, Marketplace publish). Extension packaging and the
# audit are NOT here: packaging is independent, and audit is advisory unless
# --strict-audit adds it.
GATES = [VERSION, CONTEXT, INTRO, LINKS, TAG_FREE, PREREQ, SYNC, FORMAT, TESTS,
         ANALYSIS, NOTES, EXAMPLE, DEP_NOTES, DOCS, DRYRUN]

# Steps whose IGNORED status still satisfies dependents: advisory or cosmetic
# only (index regen, working-tree report, audit, local docs). Everything else
# (tests, analysis, git, version, publish...) keeps dependents SKIPPED when
# ignored because proceeding could ship a broken or wrong release.
IGNORE_SAFE = frozenset({CAPS, TREE, AUDIT, DOCS})

# Top-N findings echoed per audit category (full list is always in the report).
TERMINAL_FINDINGS_LIMIT = 10


def _bump(version: str, kind: str) -> str:
    """Apply the automatic bump kind (patch/minor/major) to `version`."""
    return {"patch": vc.bump_patch_version, "minor": vc.bump_minor_version,
            "major": vc.bump_major_version}[kind](version)


def _register_version_files() -> None:
    """Register every file version_sync.raise_versions may rewrite (see release_manifest)."""
    release_manifest.register(
        version_sync.PUBSPEC, version_sync.PACKAGE_JSON, version_sync.PACKAGE_LOCK
    )


def _resolve_unreleased(project_dir: Path, version: str, bump: str) -> str:
    """Convert an [Unreleased] section to a concrete version; return the version.

    WHY automatic: this used to ask patch/minor/major. The former default (patch)
    is now the deterministic choice, overridable with --bump; the decision is
    printed. Without a versioned section yet, [Unreleased] IS this release.
    """
    changelog = project_dir / "CHANGELOG.md"
    if not vc.has_unreleased_section(changelog):
        return version
    if vc.validate_changelog_version(project_dir, version) is None:
        vc.update_changelog_unreleased(changelog, version)
        release_manifest.register("CHANGELOG.md")
        ui.print_success(f"CHANGELOG.md: [Unreleased] -> [{version}]")
        return version
    # Ordering case: `## [X] - Unreleased` (X = current version) plus a bare
    # `## [Unreleased]`. The bump below seals X as an older release, and the
    # later strip only targets the bumped version, so X's placeholder would
    # survive on a header that is no longer in flight. Strip it here, before the
    # bump, so whichever version ends up released or sealed has a clean header.
    if vc.strip_unreleased_suffix(changelog, version):
        release_manifest.register("CHANGELOG.md")
        ui.print_success(f"CHANGELOG.md: stripped placeholder suffix from [{version}]")
    nxt = _bump(version, bump)
    ui.print_info(f"[Unreleased] changes beyond v{version}: auto {bump} bump -> {nxt} "
                  "(override with --bump minor|major).")
    vc.update_changelog_unreleased(changelog, nxt)
    release_manifest.register("CHANGELOG.md")
    ui.print_success(f"CHANGELOG.md: [Unreleased] -> [{nxt}]")
    # The bump creates a new highest version: carry every version file up to it.
    version_sync.raise_versions(project_dir, nxt)
    _register_version_files()
    return nxt


def sync_release_version(project_dir: Path) -> str:
    """Raise every version file to the release version and return it.

    The release version is the highest of CHANGELOG.md's top release entry and
    the current file versions, so lagging files move up and nothing moves down.
    Raises StepError when that version cannot be released: it is a pre-release,
    or CHANGELOG.md has no top entry for it (files are still brought into step,
    leaving only the entry to write).
    """
    pubspec = project_dir / version_sync.PUBSPEC
    changelog = project_dir / "CHANGELOG.md"
    for path in (pubspec, changelog):
        if not path.exists():
            raise StepError(f"{path} not found")
    top = vc.get_latest_changelog_version(changelog)
    if top is None:
        raise StepError("could not extract a version from CHANGELOG.md")
    target = version_sync.highest_version(project_dir, top)
    # Checked before any write: a pre-release must not spread to the other files.
    if not re.fullmatch(r"\d+\.\d+\.\d+(\+[0-9A-Za-z.-]+)?", target):
        raise StepError(f"invalid release version '{target}'; use MAJOR.MINOR.PATCH")
    # Build metadata is not part of the release number (tags and .vsix names).
    target = target.split("+")[0]
    version_sync.raise_versions(project_dir, target)
    _register_version_files()
    if version_sync.precedence(top) < version_sync.precedence(target):
        raise StepError(f"version files are at {target} but CHANGELOG.md latest is "
                        f"{top}; add a CHANGELOG.md entry for {target}")
    return target


def resolve_version(project_dir: Path, bump: str) -> str:
    """Sync the version files, apply automatic CHANGELOG fixes, return version.

    Raises StepError when no consistent version can be determined; every
    version-dependent step is then skipped by the Report.
    """
    changelog = project_dir / "CHANGELOG.md"
    version = sync_release_version(project_dir)
    version = _resolve_unreleased(project_dir, version, bump)
    # strip_unreleased_suffix may rewrite CHANGELOG.md; registering unconditionally
    # is safe because the commit step only stages paths git reports as changed.
    release_manifest.register("CHANGELOG.md")
    if vc.strip_unreleased_suffix(changelog, version):
        ui.print_success(f"CHANGELOG.md: stripped placeholder suffix from [{version}]")
    return version


def check_intro(project_dir: Path, version: str) -> None:
    """Pin the [log] link and require the hand-written intro; StepError if missing.

    The intro is prose the script cannot invent, so a missing one is a recorded
    failure that blocks the release steps (re-run after adding it, or pass
    --allow-missing-intro). The log link is rewritten automatically.
    """
    changelog = project_dir / "CHANGELOG.md"
    link_ok = vc.update_log_link(changelog, version)
    release_manifest.register("CHANGELOG.md")
    intro_ok = vc.has_release_intro(changelog, version)
    if intro_ok and link_ok:
        ui.print_success(f"Release intro and v{version} log link present.")
        return
    url = vc.changelog_url(version, vc.parse_version(version)[0])
    missing = [m for m, ok in (("plain-language intro line", intro_ok),
                               (f"[log]({url}) link", link_ok)) if not ok]
    raise StepError("CHANGELOG.md is missing the " + " and ".join(missing))


def check_tag_free(project_dir: Path, version: str) -> None:
    """StepError when tag v{version} already exists on the remote (already released)."""
    res = subprocess.run(
        ["git", "ls-remote", "--tags", "origin", f"refs/tags/v{version}"],
        cwd=project_dir, capture_output=True, text=True, stdin=subprocess.DEVNULL,
        shell=platform_mod.get_shell_mode(), encoding="utf-8", errors="replace",
    )
    if res.returncode == 0 and res.stdout.strip():
        raise StepError(f"tag v{version} already exists on remote (already released); "
                        "add an [Unreleased] section to enable the automatic bump")


def sync_example(project_dir: Path) -> bool:
    """Raise the example app's shared constraints before the release commit."""
    # The example pubspec is the only file this step writes.
    release_manifest.register(dependency_sync.EXAMPLE_PUBSPEC)
    if not dependency_sync.sync_example_constraints(project_dir):
        ui.print_success("Example constraints are not behind the root pubspec.")
    return True


def check_dependency_notes(project_dir: Path, version: str) -> None:
    """StepError when a runtime dependency changed and the CHANGELOG omits it.

    The wording is prose the script does not invent, so the release is blocked
    until someone writes it.
    """
    missing = dependency_sync.unmentioned_changes(project_dir, version)
    if missing:
        raise StepError(f"CHANGELOG.md [{version}] does not mention these runtime "
                        "dependency changes (put the name and new version on one "
                        "line; backtick the name of a removed one): " + "; ".join(missing))
    ui.print_success("Runtime dependency changes are covered by the CHANGELOG.")


def regenerate_capabilities(project_dir: Path) -> bool:
    """Regenerate CAPABILITIES.md. Always True: a docs-index hiccup never blocks."""
    script = project_dir / "tool" / "gen_capabilities.dart"
    if not script.exists():
        ui.print_warning("tool/gen_capabilities.dart not found; skipping index regen.")
        return True
    ui.print_info("Regenerating CAPABILITIES.md index...")
    res = subprocess.run(
        ["dart", "run", "tool/gen_capabilities.dart"], cwd=project_dir,
        capture_output=True, text=True, stdin=subprocess.DEVNULL,
        shell=platform_mod.get_shell_mode(), encoding="utf-8", errors="replace",
    )
    if res.returncode != 0:
        ui.print_warning(f"Index regeneration failed (continuing): {res.stderr.strip()}")
    else:
        ui.print_success(res.stdout.strip() or "CAPABILITIES.md regenerated.")
    return True


def _show_findings(findings: dict[str, list[str]]) -> None:
    """Echo the worst few findings per category (full list is in the report file)."""
    for category, items in findings.items():
        ui.print_colored(f"    {category}: {len(items)}", ui.Color.YELLOW)
        for detail in items[:TERMINAL_FINDINGS_LIMIT]:
            ui.print_colored(f"  {detail}", ui.Color.WHITE)
        if len(items) > TERMINAL_FINDINGS_LIMIT:
            ui.print_colored(f"        ... and {len(items) - TERMINAL_FINDINGS_LIMIT} "
                             "more (see report)", ui.Color.CYAN)


def run_audit_step(project_dir: Path, rep: Report, strict: bool) -> None:
    """Run the quality audit under the central Abort/Retry/Ignore loop.

    Findings are ADVISORY (WARN, release continues, full report path printed)
    unless --strict-audit, where findings FAIL the step (prompt; unless ignored
    the release steps are skipped). An audit crash also goes to the prompt.
    """
    rerun = rep.script_cmd("--audit-only")
    result: dict = {}

    def audit_fn() -> bool:
        findings, report_path = audit.run_audit(project_dir)
        result["findings"] = findings
        result["detail"] = (f"{sum(len(v) for v in findings.values())} finding(s); "
                            f"report {report_path}")
        if findings:
            _show_findings(findings)
            ui.print_info(f"Full audit report: {report_path}")
        # Strict mode turns findings into a step failure so the prompt appears.
        if findings and strict:
            raise StepError(f"--strict-audit: {result['detail']}")
        return True

    if not rep.attempt(AUDIT, audit_fn, ExitCode.AUDIT_FAILED, rerun):
        return
    if not result["findings"]:
        ui.print_success("Audit found no quality issues.")
        rep.add(AUDIT, "OK")
        return
    # Reached only when not strict: advisory findings never block.
    ui.print_warning("Audit findings are advisory; continuing (use --strict-audit to gate).")
    rep.add(AUDIT, WARN, result["detail"], rerun)


def build_extension(project_dir: Path, version: str, rep: Report) -> None:
    """Lockstep sync and check, then `vsce package` to the single stable .vsix path.

    Recorded as LOCKSTEP and EXT_PACK. Prints the absolute .vsix path and adds it
    to the summary notes so the operator always knows which file ships.
    """
    rerun = rep.script_cmd("--extension-only")

    def lockstep() -> bool:
        # Repair lagging files here too (a file can be reverted between a failure
        # and its Retry); the check then only trips on a file that is AHEAD.
        version_sync.raise_versions(project_dir, version)
        problem = extension.check_version_lockstep(project_dir, version)
        if problem:
            raise StepError(problem)
        return True

    if not rep.run(LOCKSTEP, lockstep, ExitCode.EXTENSION_FAILED, rerun):
        rep.skip(EXT_PACK, "extension version files differ from the release version", rerun)
        return
    vsix = extension.vsix_path(project_dir, version)
    ui.print_info(f"Packaging extension -> {vsix}")

    def package() -> bool:
        ok, msg = extension.build_vsix(project_dir, version)
        if not ok:
            raise StepError(msg)
        ui.print_success(f"VSIX built: {vsix} ({vsix.stat().st_size} bytes)")
        return True

    if rep.run(EXT_PACK, package, ExitCode.EXTENSION_FAILED, rerun):
        rep.notes.append(f"VSIX: {vsix}")


def run_extension_only(project_dir: Path, version: str, rep: Report) -> None:
    """--extension-only: lockstep, package, publish the packaged file, no pub.dev."""
    build_extension(project_dir, version, rep)
    rerun = rep.script_cmd("--extension-only")
    if not rep.gate(EXT_PUB, [EXT_PACK], rerun):
        return
    job = parallel_extension.start_extension(project_dir, extension.vsix_path(project_dir, version))
    finish_extension(job, project_dir, version, rep)


def finish_extension(job: Any, project_dir: Path, version: str, rep: Report) -> None:
    """Join the background upload and record the Marketplace outcome.

    The first attempt reports the already-running job; a Retry starts a fresh
    upload of the same .vsix and waits for it.
    """
    rerun = rep.script_cmd("--extension-only")
    jobs = [job]

    def publish() -> bool:
        # Retry path: the previous job is spent, so start a new one.
        current = jobs.pop() if jobs else parallel_extension.start_extension(
            project_dir, extension.vsix_path(project_dir, version))
        result = current.join()
        if parallel_extension.report_extension(result, version):
            return True
        raise StepError(f"vsce exit {result.code}")

    rep.run(EXT_PUB, publish, ExitCode.EXTENSION_FAILED, rerun)


def _pre_release_steps(project_dir: Path, args: Any, rep: Report, ctx: dict) -> None:
    """Independent verification steps. Each runs regardless of the others."""
    full = rep.script_cmd("--full-tests")
    cd = f'cd "{project_dir}"; '
    rep.run(PREREQ, lambda: workflow.check_prerequisites(project_dir),
            ExitCode.PREREQUISITES_FAILED, rep.script_cmd())
    rep.run(TREE, lambda: workflow.check_working_tree(project_dir)[0],
            ExitCode.WORKING_TREE_FAILED, f"{cd}git status")
    # Needs a known branch; skipped (not crashed) when release-context failed.
    if rep.gate(SYNC, [CONTEXT], rep.script_cmd()):
        rep.run(SYNC, lambda: workflow.check_remote_sync(project_dir, ctx["branch"]),
                ExitCode.WORKING_TREE_FAILED, f"{cd}git pull origin {ctx['branch']}")
    rep.run(CAPS, lambda: regenerate_capabilities(project_dir), ExitCode.VALIDATION_FAILED,
            f"{cd}dart run tool/gen_capabilities.dart")
    rep.run(FORMAT, lambda: workflow.format_code(project_dir),
            ExitCode.VALIDATION_FAILED, f"{cd}dart format .")
    rep.run(TESTS, lambda: workflow.run_tests(project_dir, full=args.full_tests,
                                              workers=args.test_workers),
            ExitCode.TEST_FAILED, full)
    rep.run(ANALYSIS, lambda: workflow.run_analysis(project_dir),
            ExitCode.ANALYSIS_FAILED, f"{cd}flutter analyze")


def _notes_step(project_dir: Path, version: str, rep: Report, ctx: dict) -> None:
    """Validate the CHANGELOG section and capture release notes into ctx."""
    def notes() -> bool:
        ok, text = workflow.validate_changelog(project_dir, version)
        ctx["notes"] = text
        return ok

    rep.run(NOTES, notes, ExitCode.CHANGELOG_FAILED, rep.script_cmd())

    def dependency_notes() -> bool:
        check_dependency_notes(project_dir, version)
        return True

    # Both run before dry-run and commit, so the release carries their result.
    rep.run(EXAMPLE, lambda: sync_example(project_dir), ExitCode.VALIDATION_FAILED,
            rep.script_cmd())
    rep.run(DEP_NOTES, dependency_notes, ExitCode.CHANGELOG_FAILED,
            f"edit CHANGELOG.md, then {rep.script_cmd()}")
    rep.run(DOCS, lambda: workflow.generate_docs(project_dir, full=bool(ctx['full_docs'])),
            ExitCode.VALIDATION_FAILED, f'cd "{project_dir}"; dart doc')
    rep.run(DRYRUN, lambda: workflow.pre_publish_validation(project_dir),
            ExitCode.VALIDATION_FAILED, f'cd "{project_dir}"; flutter pub publish --dry-run')


def _release_steps(project_dir: Path, version: str, rep: Report, ctx: dict) -> Any:
    """Irreversible steps; each skipped (not attempted) unless its deps are OK."""
    rerun = rep.script_cmd()
    branch = ctx["branch"]
    job = None
    if rep.gate(COMMIT, ctx["gates"], rerun):
        rep.run(COMMIT, lambda: workflow.git_commit_and_push(project_dir, version, branch),
                ExitCode.GIT_FAILED, rerun)
    if rep.gate(TAG, [COMMIT], rerun):
        rep.run(TAG, lambda: workflow.create_git_tag(project_dir, version),
                ExitCode.GIT_FAILED, rerun)
    if rep.gate(TRIGGER, [TAG], rerun):
        rep.run(TRIGGER, lambda: workflow.publish_to_pubdev(project_dir),
                ExitCode.PUBLISH_FAILED, rerun)
    # Marketplace upload overlaps the pub.dev wait; needs the tag pushed (release
    # is real) and the packaged file, but NOT pub.dev success.
    if ctx["extension"] and rep.gate(EXT_PUB, [TAG, EXT_PACK], rep.script_cmd("--extension-only")):
        job = parallel_extension.start_extension(
            project_dir, extension.vsix_path(project_dir, version))
    return job


def _github_and_verify(project_dir: Path, version: str, rep: Report, ctx: dict) -> None:
    """GitHub release and pub.dev verification (both need the pushed tag)."""
    rel = f'gh release create v{version} --title "Release v{version}" --notes-file CHANGELOG.md'
    if rep.gate(GH_REL, [TAG], rel):
        def release() -> bool:
            ok, err = workflow.create_github_release(project_dir, version, ctx["notes"])
            if not ok:
                raise StepError(str(err))
            return True
        rep.run(GH_REL, release, ExitCode.GIT_FAILED, f'cd "{project_dir}"; {rel}')
    if not rep.gate(VERIFY, [TAG, TRIGGER], rep.script_cmd()):
        return
    published = rep.run(
        VERIFY, lambda: workflow.verify_published(project_dir, ctx["package"], version),
        ExitCode.PUBLISH_FAILED,
        f"gh run rerun --failed  (or push tag v{version} again)",
        f"pub.dev does not serve {version}")
    if not published:
        repo = workflow.extract_repo_path(ctx["remote"])
        try:
            webbrowser.open(f"https://github.com/{repo}/actions")
        except Exception:  # noqa: BLE001 - opening a browser is a convenience only
            pass


def _show_changelog(project_dir: Path) -> bool:
    """Display the CHANGELOG; a step so a display crash reaches the prompt."""
    vc.display_changelog(project_dir)
    return True


def run_release(project_dir: Path, args: Any, rep: Report) -> None:
    """Full pipeline: every independent step runs; dependents skip on failure."""
    ctx: dict = {"extension": not args.skip_extension, "full_docs": args.full_docs,
                 "branch": "", "remote": "", "package": ""}
    state: dict[str, str] = {}

    def gather() -> bool:
        # WHY a step: git/pubspec lookups can raise; they must hit the prompt.
        ctx["branch"] = workflow.get_current_branch(project_dir)
        ctx["remote"] = workflow.get_remote_url(project_dir)
        ctx["package"] = vc.get_package_name(project_dir / "pubspec.yaml")
        return True

    rep.run(CONTEXT, gather, ExitCode.VALIDATION_FAILED, rep.script_cmd())

    def resolve() -> bool:
        state["v"] = resolve_version(project_dir, args.bump)
        return True

    rep.run(VERSION, resolve, ExitCode.CHANGELOG_FAILED, rep.script_cmd())
    version = state.get("v")
    gates = list(GATES)
    if args.allow_missing_intro:
        gates.remove(INTRO)
    if args.strict_audit:
        gates.append(AUDIT)
    ctx["gates"] = gates
    if version:
        _version_steps(project_dir, version, args, rep)
        rep.run("changelog-display", lambda: _show_changelog(project_dir),
                ExitCode.CHANGELOG_FAILED, rep.script_cmd())
    else:
        for name in (INTRO, TAG_FREE, LOCKSTEP, EXT_PACK):
            rep.skip(name, "no valid version (see 'version' failure)", rep.script_cmd())
    if not args.skip_audit:
        run_audit_step(project_dir, rep, args.strict_audit)
    _pre_release_steps(project_dir, args, rep, ctx)
    if version:
        _notes_step(project_dir, version, rep, ctx)
        if ctx["extension"]:
            build_extension(project_dir, version, rep)
    else:
        # These all need a release version to name the section or baseline.
        for name in (NOTES, EXAMPLE, DEP_NOTES, DOCS, DRYRUN):
            rep.skip(name, "no valid version (see 'version' failure)", rep.script_cmd())
    job = _release_steps(project_dir, version or "", rep, ctx) if version else None
    if version:
        _github_and_verify(project_dir, version, rep, ctx)
    else:
        # No version: nothing irreversible can be named or attempted.
        for name in (COMMIT, TAG, TRIGGER, GH_REL, VERIFY):
            rep.skip(name, "no valid version", rep.script_cmd())
    if job is not None:
        finish_extension(job, project_dir, version or "", rep)


def _version_steps(project_dir: Path, version: str, args: Any, rep: Report) -> None:
    """Version-dependent pre-checks: CHANGELOG intro/link, retarget links, tag free."""
    def intro() -> bool:
        check_intro(project_dir, version)
        return True

    if args.allow_missing_intro:
        try:
            check_intro(project_dir, version)
            rep.add(INTRO, "OK")
        except StepError as exc:
            ui.print_warning(f"--allow-missing-intro: continuing despite: {exc}")
            rep.add(INTRO, WARN, str(exc))
    else:
        rep.run(INTRO, intro, ExitCode.CHANGELOG_FAILED,
                f"edit CHANGELOG.md, then {rep.script_cmd()}")
    # A new major pushes the previous one onto its N.x/ page; rewrite now so the
    # release commit carries them.
    def links() -> bool:
        # retarget_old_major_links rewrites CHANGELOG.md and, on a new major, the
        # history archive; omitting the archive once left it out of the commit.
        release_manifest.register("CHANGELOG.md", "CHANGELOG_HISTORY.md")
        for name in vc.retarget_old_major_links(project_dir, version):
            ui.print_success(f"{name}: moved older-major links to their N.x/ pages")
        return True

    rep.run(LINKS, links, ExitCode.CHANGELOG_FAILED, rep.script_cmd())

    def tag() -> bool:
        check_tag_free(project_dir, version)
        return True

    rep.run(TAG_FREE, tag, ExitCode.VALIDATION_FAILED, rep.script_cmd())
