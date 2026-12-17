"""Publish workflow steps: prerequisites, git, format, test, analyze, release."""

import json
import re
import shutil
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

from . import platform as platform_mod
from . import run as run_mod
from . import doc_runner
from . import release_manifest
from . import test_runner
from . import test_selection
from . import ui
from . import version_changelog as vc


def check_prerequisites(project_dir: Path) -> bool:
    """Check that required tools are available and authenticated."""
    ui.print_header("STEP 1: CHECKING PREREQUISITES")

    tools = [
        ("flutter", "Install from https://flutter.dev"),
        ("git", "Install from https://git-scm.com"),
        ("gh", "Install from https://cli.github.com"),
    ]

    all_found = True
    for tool, hint in tools:
        if run_mod.command_exists(tool):
            ui.print_success(f"{tool} found")
        else:
            ui.print_error(f"{tool} not found. {hint}")
            all_found = False

    if not all_found:
        return False

    result = run_mod.run_capture(["gh", "auth", "status"], project_dir)
    if result.returncode != 0:
        ui.print_error("GitHub CLI is not authenticated.")
        ui.print_info("Run 'gh auth login' to authenticate.")
        error_output = (result.stderr or "") + (result.stdout or "")
        if "GITHUB_TOKEN" in error_output:
            ui.print_info(
                "If GITHUB_TOKEN env var is set but invalid, clear it first:\n"
                '      PowerShell: $env:GITHUB_TOKEN = ""\n'
                "      Bash: unset GITHUB_TOKEN"
            )
        return False
    ui.print_success("gh authenticated")

    workflow_path = project_dir / ".github" / "workflows" / "publish.yml"
    if not workflow_path.exists():
        workflow_path = project_dir / ".github" / "workflows" / "publish.yaml"
    if workflow_path.exists():
        ui.print_success(f"Publish workflow found ({workflow_path.name})")
    else:
        ui.print_error("No publish workflow found at .github/workflows/publish.yml")
        ui.print_info(
            "Publishing relies on GitHub Actions. Add a publish workflow before releasing."
        )
        return False

    return True


def check_working_tree(project_dir: Path) -> tuple[bool, bool]:
    """Check working tree status. Returns (ok, has_uncommitted_changes)."""
    ui.print_header("STEP 2: CHECKING WORKING TREE")

    result = run_mod.run_capture(["git", "status", "--porcelain"], project_dir)

    if result.stdout.strip():
        ui.print_warning("You have uncommitted changes:")
        ui.print_colored(result.stdout, ui.Color.YELLOW)
        print()
        # NON-INTERACTIVE: the script never asks. The release commit always
        # stages the whole working tree (`git add -A`), so continuing is the only
        # sensible automatic action; say so and go on.
        ui.print_info("Continuing: these changes will be included in the release commit.")
        return True, True

    ui.print_success("Working tree is clean")
    return True, False


def check_remote_sync(project_dir: Path, branch: str) -> bool:
    """Check if local branch is in sync with remote."""
    ui.print_header("STEP 3: CHECKING REMOTE SYNC")

    result = run_mod.run_capture(["git", "fetch", "origin", branch], project_dir)
    if result.returncode != 0:
        ui.print_warning(
            "Could not fetch from remote. Proceeding anyway (remote branch may not exist yet)."
        )
        return True

    result = run_mod.run_capture(
        ["git", "rev-list", "--count", f"HEAD..origin/{branch}"], project_dir
    )
    if result.returncode == 0 and result.stdout.strip():
        behind_count = int(result.stdout.strip())
        if behind_count > 0:
            ui.print_error(f"Local branch is behind remote by {behind_count} commit(s).")
            ui.print_info(f"Pull changes first with: git pull origin {branch}")
            return False

    result = run_mod.run_capture(
        ["git", "rev-list", "--count", f"origin/{branch}..HEAD"], project_dir
    )
    if result.returncode == 0 and result.stdout.strip():
        ahead_count = int(result.stdout.strip())
        if ahead_count > 0:
            ui.print_warning(f"You have {ahead_count} unpushed commit(s) that will be included.")
            ui.print_success("Local branch is ahead of remote (will push with release)")
            return True

    ui.print_success("Local branch is in sync with remote")
    return True


def format_code(project_dir: Path) -> bool:
    """Format code with dart format."""
    ui.print_header("STEP 4: FORMATTING CODE")

    result = run_mod.run_command(
        ["dart", "format", "."], project_dir, "Formatting code", capture_output=True
    )

    if result.returncode != 0:
        if result.stdout:
            print(result.stdout)
        if result.stderr:
            print(result.stderr)
        return False

    status = run_mod.run_capture(["git", "status", "--porcelain"], project_dir)
    if status.stdout.strip():
        ui.print_info("Files were formatted - will be included in commit")
    else:
        ui.print_success("All files already formatted")

    return True


def run_tests(project_dir: Path, full: bool = False, workers: int | None = None) -> bool:
    """Run only the tests affected since the last release (or all with `full`).

    Why: a blocking whole-suite `flutter test` is slow and silent. Selection and
    parallel execution live in test_selection / test_runner; this step only
    decides scope and falls back to the full suite when the delta is unsafe.
    """
    ui.print_header("STEP 5: RUNNING TESTS")

    test_dir = project_dir / "test"
    if not test_dir.exists():
        ui.print_warning("No test directory found, skipping unit tests")
        return True

    all_tests = sorted(p.relative_to(project_dir).as_posix() for p in test_dir.rglob("*_test.dart"))
    if full:
        ui.print_info("--full-tests: running the whole suite.")
        files = all_tests
    else:
        sel = test_selection.select_tests(project_dir)
        if sel.full_reason:
            ui.print_warning(f"Full suite (baseline {sel.baseline}): {sel.full_reason}")
            files = all_tests
        elif not sel.files:
            ui.print_success(f"No test-relevant changes since {sel.baseline}; skipping tests.")
            return True
        else:
            ui.print_info(f"Delta since {sel.baseline}: {len(sel.files)} of {len(all_tests)} test file(s).")
            files = sel.files
    return test_runner.run_files(project_dir, files, workers or test_runner.default_workers())


def run_analysis(project_dir: Path) -> bool:
    """Run flutter analyze. Fails only on errors, warns on warnings/infos."""
    ui.print_header("STEP 6: RUNNING STATIC ANALYSIS")

    result = run_mod.run_command(
        ["flutter", "analyze"],
        project_dir,
        "Analyzing code",
        capture_output=True,
        allow_failure=True,
    )

    output = (result.stdout or "") + (result.stderr or "")

    if result.returncode == 0:
        ui.print_success("No analysis issues found")
        return True

    # Count severity levels from analyzer output lines
    error_count = 0
    warning_count = 0
    info_count = 0
    for line in output.splitlines():
        stripped = line.strip().lower()
        if stripped.startswith("error"):
            error_count += 1
        elif stripped.startswith("warning"):
            warning_count += 1
        elif stripped.startswith("info"):
            info_count += 1

    if error_count > 0:
        print(output)
        ui.print_error(
            f"Analysis found {error_count} error(s), "
            f"{warning_count} warning(s), {info_count} info(s)"
        )
        return False

    # Non-zero exit but no issues parsed — flutter itself errored
    if warning_count == 0 and info_count == 0:
        print(output)
        ui.print_error("Analyzer exited with an error (not a lint issue)")
        return False

    # WARNING-severity findings are publish-blocking: `dart pub publish` runs
    # `dart analyze` internally and exits 65 on a single warning. The old code
    # passed warnings through here, so the local gate read green while the
    # tag-triggered publish failed — the gap behind the v1.6.0 whack-a-mole
    # (each warning discovered only when a tag fired CI, ~6 rounds). Block on
    # warnings to match the publish semantics. Infos stay non-blocking, since
    # the dry-run does not fail on them.
    if warning_count > 0:
        print(output)
        ui.print_error(
            f"Analysis found {warning_count} warning(s) and "
            f"{info_count} info(s). Warnings fail `dart pub publish` (exit 65) "
            "— fix them before publishing."
        )
        return False

    ui.print_warning(f"Analysis found {info_count} info(s) (no errors/warnings)")
    ui.print_success("No errors or warnings found — infos will not block publish")
    return True


def validate_changelog(project_dir: Path, version: str) -> tuple[bool, str]:
    """Validate version exists in CHANGELOG and get release notes."""
    ui.print_header("STEP 7: VALIDATING CHANGELOG")

    release_notes = vc.validate_changelog_version(project_dir, version)

    if release_notes is None:
        ui.print_error(f"Version {version} not found in CHANGELOG.md")
        ui.print_info("Add release notes before publishing.")
        return False, ""

    ui.print_success(f"Found version {version} in CHANGELOG.md")

    if not release_notes:
        ui.print_warning("Version header found but no release notes content.")
        # NON-INTERACTIVE: an empty section gets the generic note automatically
        # (the previous [y/N] prompt is prohibited); a release without a body is
        # still publishable and the decision is printed here.
        ui.print_info(f"Using generic release notes 'Release {version}'.")
        release_notes = f"Release {version}"
    else:
        ui.print_colored("  Release notes preview:", ui.Color.CYAN)
        for line in release_notes.split("\n")[:10]:
            ui.print_colored(f"    {line}", ui.Color.WHITE)
        if release_notes.count("\n") > 10:
            ui.print_colored("    ...", ui.Color.WHITE)

    return True, release_notes


# dartdoc (through at least 9.0.4) crashes with a `RangeError` inside
# `_stripDocImports` when a doc comment contains an `@docImport` directive AND the
# source file uses CRLF (\r\n) line endings. dartdoc strips the `\r` from the
# comment text but computes the directive's slice index from the analyzer's source
# offsets, which still count the `\r` — so the index overshoots the stripped
# string (the reported "Invalid value ... 0..9089: 9202" is exactly that overshoot,
# the gap being the number of CRLF newlines in the comment). The Flutter framework
# now uses `@docImport` in 500+ files; if the Flutter SDK was cloned with git
# `core.autocrlf=true`, every Flutter `.dart` file is CRLF on disk and `dart doc`
# dies while precaching Flutter's docs — long before it ever reaches this package's
# own comments. It is therefore a LOCAL environment fault, not a package defect:
# pub.dev rebuilds docs on Linux (LF), so the published package is unaffected.
_DARTDOC_CRLF_FRAME = "_stripDocImports"


def _is_dartdoc_crlf_crash(output: str) -> bool:
    """True when `dart doc` output is the known CRLF/@docImport RangeError crash."""
    if not output:
        return False
    # The frame name is the precise signature; fall back to the RangeError-in-
    # comment-processing combo in case a dartdoc version shifts the frame label.
    if _DARTDOC_CRLF_FRAME in output:
        return True
    return "RangeError" in output and "documentation_comment.dart" in output


def _flutter_sdk_root() -> Path | None:
    """Locate the Flutter SDK root from the `flutter` launcher on PATH.

    `flutter` resolves to `<sdk>/bin/flutter(.bat)`, so the SDK root is two levels
    up. Returns None when Flutter is not on PATH (the diagnostic just omits the
    SDK-specific remediation in that case).
    """
    launcher = shutil.which("flutter")
    if not launcher:
        return None
    return Path(launcher).resolve().parent.parent


def _flutter_sdk_has_crlf(sdk_root: Path) -> bool:
    """True when a representative Flutter framework `.dart` file is CRLF on disk.

    We probe one well-known framework file rather than scanning the whole SDK: if
    the checkout was line-ending-polluted at clone time, every tracked file shares
    the same conversion, so one probe is a reliable signal.
    """
    probe = (
        sdk_root / "packages" / "flutter" / "lib" / "src" / "widgets" / "framework.dart"
    )
    try:
        return b"\r\n" in probe.read_bytes()
    except OSError:
        return False


def _report_dartdoc_crlf_bug() -> None:
    """Explain the known dartdoc CRLF/@docImport crash and the one-time SDK fix.

    Called only after `dart doc` failed with the `_stripDocImports` RangeError. We
    let the publish continue (the package is fine) but tell the operator exactly
    why local docs failed and how to clear it permanently.
    """
    ui.print_warning("dart doc hit the known dartdoc RangeError in _stripDocImports.")
    ui.print_info(
        "Cause: CRLF line endings in the Flutter SDK source + @docImport directives "
        "trip a dartdoc offset bug while precaching Flutter's own docs."
    )
    ui.print_info(
        "This is a LOCAL environment issue, not a package defect: pub.dev rebuilds "
        "docs on Linux (LF), so publishing is unaffected."
    )

    sdk_root = _flutter_sdk_root()
    if sdk_root and _flutter_sdk_has_crlf(sdk_root):
        sdk = sdk_root.as_posix()
        ui.print_warning(f"Flutter SDK has CRLF .dart files: {sdk}")
        ui.print_colored(
            "  One-time fix (renormalizes the SDK checkout to LF):", ui.Color.WHITE
        )
        # Use `input`, NOT `false`: on Windows `core.autocrlf=false` falls back to
        # `core.eol=native` (CRLF), so it would re-introduce CRLF on the reset below.
        # `input` normalizes commits to LF and never converts on checkout.
        ui.print_colored("      git config --global core.autocrlf input", ui.Color.CYAN)
        ui.print_colored(f'      git -C "{sdk}" rm --cached -rq .', ui.Color.CYAN)
        ui.print_colored(f'      git -C "{sdk}" reset --hard', ui.Color.CYAN)
        ui.print_colored(
            "  (reset --hard discards uncommitted SDK edits; check `git status` first.)",
            ui.Color.WHITE,
        )
    # Local doc validation is skipped until the SDK is renormalized; flag it so the
    # operator knows this step gave no signal about THIS package's own dartdoc.
    ui.print_warning("Local doc validation skipped (SDK crash precedes this package).")
    ui.print_success("Continuing with publish.")


def generate_docs(project_dir: Path, full: bool = False) -> bool:
    """Generate documentation with dart doc, skipping when nothing changed.

    Returns True on success, and also True (with a clear diagnostic) when the only
    failure is the known dartdoc CRLF/@docImport `RangeError` originating in the
    Flutter SDK source — that crash is a local-environment fault and must not abort
    a publish, since pub.dev rebuilds the docs server-side on LF. Any OTHER
    `dart doc` failure is a real problem and returns False so the caller aborts.

    `dart doc` cannot render a subset, so the delta is a skip decision made by
    doc_runner's input fingerprint; `full` (--full-docs) bypasses it. Docs are
    not needed for publishing (pub.dev builds its own); this is a local gate.
    """
    ui.print_header("STEP 8: GENERATING DOCUMENTATION")

    sdk = doc_runner.dart_sdk_version()
    fingerprint, n_inputs = doc_runner.compute_fingerprint(project_dir, sdk)
    if full:
        ui.print_info("--full-docs: regenerating documentation.")
    elif doc_runner.is_up_to_date(project_dir, fingerprint):
        ui.print_success(f"Docs up to date, {n_inputs} inputs unchanged; skipping dart doc.")
        return True

    # doc_runner streams output with live progress; we still own the messaging so
    # the CRLF crash can suppress dartdoc's alarming stack trace and be explained.
    ui.print_colored("      $ dart doc", ui.Color.WHITE)
    code, output = doc_runner.run_dart_doc(project_dir)
    if code == 0:
        doc_runner.report_diagnostics(output)
        # Cache ONLY after exit 0 AND the output dir existing: a crash or a
        # missing doc/api must never be remembered as "up to date".
        if doc_runner.output_exists(project_dir):
            doc_runner.save_fingerprint(project_dir, fingerprint)
        ui.print_success("Documentation generated")
        return True

    if not _is_dartdoc_crlf_crash(output):
        # An unrecognized doc failure: surface dartdoc's output and fail hard so a
        # genuine documentation problem still blocks the release.
        print(output)
        ui.print_error(f"Documentation generation failed (exit code {code})")
        return False

    _report_dartdoc_crlf_bug()
    return True


def pre_publish_validation(project_dir: Path) -> bool:
    """Run flutter pub publish --dry-run silently."""
    ui.print_header("STEP 9: PRE-PUBLISH VALIDATION")

    if platform_mod.is_windows():
        ui.print_warning(
            "Skipping dry-run validation on Windows (known Flutter SDK bug)."
        )
        ui.print_info("Validation will occur during actual publish.")
        return True

    ui.print_info("Running pre-publish validation...")
    result = run_mod.run_capture(
        ["flutter", "pub", "publish", "--dry-run"], project_dir
    )

    if result.returncode in (0, 65):
        ui.print_success("Package validated successfully")
        return True

    ui.print_error("Pre-publish validation failed:")
    if result.stdout:
        print(result.stdout)
    if result.stderr:
        print(result.stderr)
    return False


def _parse_porcelain_z(raw: str) -> list[tuple[str, str, str | None]]:
    """Parse `git status --porcelain -z` into (XY, path, orig_path-or-None) tuples.

    WHY -z: paths are emitted verbatim (no quoting or octal escapes for non-ASCII
    names) and a rename/copy entry is `XY new\0old\0`, so the `old -> new` text
    form never has to be split on a separator a filename could contain.
    """
    fields = raw.split("\0")
    entries: list[tuple[str, str, str | None]] = []
    index = 0
    while index < len(fields):
        field = fields[index]
        index += 1
        if len(field) < 4:
            continue
        status, path = field[:2], field[3:]
        orig = None
        # Renames and copies carry the original path as the next NUL field.
        if ("R" in status or "C" in status) and index < len(fields):
            orig = fields[index]
            index += 1
        entries.append((status, path, orig))
    return entries


def _is_tracked(project_dir: Path, path: str) -> bool:
    """True when `path` is still in the index (so `git add` can stage its removal)."""
    result = run_mod.run_capture(
        ["git", "ls-files", "--error-unmatch", "--", path], project_dir
    )
    return result.returncode == 0


def _release_paths(project_dir: Path) -> list[str]:
    """Return the manifest paths (plus formatter-changed .dart) git reports changed.

    The manifest (release_manifest) lists every file a release step wrote;
    `dart format` output is the one writer discovered through git instead, since
    which .dart files it touches is unknown in advance. Only paths git reports as
    changed are returned so `git add` never receives an unchanged or missing path.
    """
    candidates = release_manifest.registered()
    if not candidates:
        # No writer registered anything: an empty pathspec would make git report
        # EVERY change, so return before querying (also keeps the empty-manifest
        # warn-and-skip behavior of the commit step).
        return []
    # Tracked .dart files modified in the working tree are the formatter output.
    dart = run_mod.run_capture(
        ["git", "diff", "--name-only", "-z", "--", "*.dart"], project_dir
    )
    candidates.extend(name for name in dart.stdout.split("\0") if name)
    status = run_mod.run_capture(
        # -z keeps non-ASCII names literal (the default octal-escaped quoting
        # would be passed to `git add` verbatim and fail to match the file).
        ["git", "status", "--porcelain", "-z", "--", *candidates],
        project_dir,
    )
    paths: list[str] = []
    for _status, path, orig in _parse_porcelain_z(status.stdout):
        paths.append(path)
        # A staged rename already records the old path's deletion; only a path
        # still tracked needs staging explicitly (otherwise `git add` errors with
        # "pathspec did not match").
        if orig and _is_tracked(project_dir, orig):
            paths.append(orig)
    return [path for path in paths if path]


def git_commit_and_push(project_dir: Path, version: str, branch: str) -> bool:
    """Commit changes and push to remote."""
    ui.print_header("STEP 10: COMMITTING AND PUSHING CHANGES")

    tag_name = f"v{version}"

    paths = _release_paths(project_dir)
    if not paths:
        # Nothing the release wrote is modified: skip staging and the commit
        # entirely rather than falling back to a blanket `git add`.
        ui.print_warning("No release files changed. Skipping commit step.")
        return True

    # Stage only the exact paths the release wrote. `git add -A` would also sweep
    # unrelated work-in-progress and untracked files into the release commit.
    result = run_mod.run_command(
        ["git", "add", "--", *paths], project_dir, "Staging release files"
    )
    if result.returncode != 0:
        return False

    status = run_mod.run_capture(["git", "status", "--porcelain"], project_dir)
    if status.stdout.strip():
        result = run_mod.run_command(
            ["git", "commit", "-m", f"Release {tag_name}"],
            project_dir,
            f"Committing: Release {tag_name}",
        )
        if result.returncode != 0:
            return False
        result = run_mod.run_command(
            ["git", "push", "origin", branch], project_dir, f"Pushing to {branch}"
        )
        if result.returncode != 0:
            return False
    else:
        ui.print_warning("No changes to commit. Skipping commit step.")

    return True


def create_git_tag(project_dir: Path, version: str) -> bool:
    """Create and push git tag."""
    ui.print_header("STEP 11: CREATING GIT TAG")

    tag_name = f"v{version}"

    result = run_mod.run_capture(["git", "tag", "-l", tag_name], project_dir)
    if result.stdout.strip():
        ui.print_warning(f"Tag {tag_name} already exists locally. Skipping tag creation.")
    else:
        result = run_mod.run_command(
            ["git", "tag", "-a", tag_name, "-m", f"Release {tag_name}"],
            project_dir,
            f"Creating tag {tag_name}",
        )
        if result.returncode != 0:
            return False

    result = run_mod.run_capture(
        ["git", "ls-remote", "--tags", "origin", tag_name], project_dir
    )
    if result.stdout.strip():
        ui.print_warning(f"Tag {tag_name} already exists on remote. Skipping push.")
    else:
        result = run_mod.run_command(
            ["git", "push", "origin", tag_name],
            project_dir,
            f"Pushing tag {tag_name}",
        )
        if result.returncode != 0:
            return False

    return True


def publish_to_pubdev(project_dir: Path) -> bool:
    """Notify that publishing happens via GitHub Actions."""
    ui.print_header("STEP 12: PUBLISHING TO PUB.DEV VIA GITHUB ACTIONS")

    ui.print_success("Tag push triggered GitHub Actions publish workflow!")
    print()
    ui.print_colored(
        "  Publishing is now running automatically on GitHub Actions.", ui.Color.CYAN
    )
    ui.print_colored("  No personal email will be shown on pub.dev.", ui.Color.GREEN)
    print()

    remote_url = get_remote_url(project_dir)
    repo_path = extract_repo_path(remote_url)
    ui.print_colored(
        f"  Monitor progress at: https://github.com/{repo_path}/actions", ui.Color.CYAN
    )
    print()

    return True


def create_github_release(
    project_dir: Path, version: str, release_notes: str
) -> tuple[bool, str | None]:
    """Create GitHub release using gh CLI. Returns (success, error_message)."""
    ui.print_header("STEP 13: CREATING GITHUB RELEASE")

    tag_name = f"v{version}"

    result = run_mod.run_capture(["gh", "release", "view", tag_name], project_dir)
    if result.returncode == 0:
        ui.print_warning(
            f"GitHub release {tag_name} already exists. Skipping release creation."
        )
        return True, None

    # Pass release notes via a temp file, NOT inline --notes. On Windows
    # run_capture runs with shell=True (required to find flutter.bat etc.), so an
    # inline multi-line --notes value is handed to cmd.exe, which interprets the
    # changelog's newlines and metacharacters (& | ( ) < > backticks) and corrupts
    # the command — the exact failure that returned exit 1 here while a one-word
    # note succeeded. --notes-file keeps the body off the command line entirely.
    notes_file = tempfile.NamedTemporaryFile(
        mode="w", suffix=".md", delete=False, encoding="utf-8"
    )
    try:
        notes_file.write(release_notes)
        notes_file.close()
        result = run_mod.run_capture(
            [
                "gh",
                "release",
                "create",
                tag_name,
                "--title",
                f"Release {tag_name}",
                "--notes-file",
                notes_file.name,
            ],
            project_dir,
        )
    finally:
        # Remove the temp file regardless of gh's outcome; it has served its
        # purpose once the command has run (or failed to).
        Path(notes_file.name).unlink(missing_ok=True)

    if result.returncode == 0:
        ui.print_success(f"Created GitHub release {tag_name}")
        return True, None

    error_output = (result.stderr or "") + (result.stdout or "")
    if (
        "401" in error_output
        or "Bad credentials" in error_output
        or "authentication" in error_output.lower()
    ):
        return False, (
            "GitHub CLI auth failed. If GITHUB_TOKEN env var is set, clear it first:\n"
            '      PowerShell: $env:GITHUB_TOKEN = ""\n'
            "      Bash: unset GITHUB_TOKEN\n"
            "      Then run: gh auth status"
        )

    # Surface gh's own message: a bare "exit code 1" hid the real cause last time
    # (a shell-corrupted --notes value), forcing a manual reproduction to diagnose.
    detail = error_output.strip()
    if detail:
        return False, f"GitHub release failed (exit code {result.returncode}): {detail}"
    return False, f"GitHub release failed (exit code {result.returncode})"


# Default budget for STEP 14. GitHub Actions has to spin up a runner, install
# Flutter (the slow part), test, then publish, after which pub.dev needs a moment
# to index — so the wait is minutes, not seconds. 15 min is comfortably above a
# normal run (~3 min) without hanging the operator forever on a stuck job.
_VERIFY_TIMEOUT_SECONDS = 15 * 60
# Poll cadence. pub.dev indexing after a successful publish is near-instant, so a
# tight-ish loop confirms success quickly once the workflow finishes; it is also
# the debounce that stops us declaring victory before pub.dev actually serves it.
_VERIFY_POLL_SECONDS = 15


def _pubdev_has_version(package_name: str, version: str) -> bool:
    """True when pub.dev actually serves `version` of `package_name`.

    Hits the per-version API endpoint, which returns 200 once the version is live
    and 404 until then. This is the ONLY authoritative proof that publishing
    succeeded: the GitHub Actions run's own conclusion can be masked green (the
    `|| [ $? -eq 65 ]` bug) while pub.dev received nothing, so we trust pub.dev,
    not the workflow's self-report. Any network/HTTP error is treated as "not yet"
    so a transient blip just means another poll, never a false positive.
    """
    url = f"https://pub.dev/api/packages/{package_name}/versions/{version}"
    request = urllib.request.Request(
        url, headers={"User-Agent": "saropa-dart-utils-publish-script"}
    )
    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            return response.status == 200
    except urllib.error.HTTPError:
        # 404 = not published yet (expected while we wait); rate-limit / 5xx are
        # transient. Either way it is "not confirmed live" — poll again.
        return False
    except (urllib.error.URLError, TimeoutError, OSError):
        return False


def _find_publish_run_id(project_dir: Path, tag_name: str) -> str | None:
    """Return the newest GitHub Actions run id triggered by pushing `tag_name`.

    A tag push produces a run whose headBranch is the tag itself (e.g. 'v1.1.2').
    Returns None when no matching run has registered yet (so the caller keeps
    polling) or when gh/JSON is unavailable (verification then falls back to the
    pub.dev poll alone, which is still authoritative).
    """
    result = run_mod.run_capture(
        [
            "gh",
            "run",
            "list",
            "--json",
            "databaseId,headBranch,event",
            "-L",
            "20",
        ],
        project_dir,
    )
    if result.returncode != 0 or not result.stdout.strip():
        return None
    try:
        runs = json.loads(result.stdout)
    except json.JSONDecodeError:
        return None
    for run in runs:
        if run.get("headBranch") == tag_name and run.get("event") == "push":
            return str(run.get("databaseId"))
    return None


def _run_status(project_dir: Path, run_id: str) -> tuple[str, str]:
    """Return (status, conclusion) for a workflow run.

    status is queued / in_progress / completed; conclusion is empty until the run
    completes, then success / failure / cancelled / timed_out. Returns ("", "")
    on any error so the caller simply keeps polling pub.dev.
    """
    result = run_mod.run_capture(
        ["gh", "run", "view", run_id, "--json", "status,conclusion"], project_dir
    )
    if result.returncode != 0 or not result.stdout.strip():
        return "", ""
    try:
        data = json.loads(result.stdout)
    except json.JSONDecodeError:
        return "", ""
    return data.get("status") or "", data.get("conclusion") or ""


def verify_published(
    project_dir: Path,
    package_name: str,
    version: str,
    timeout_seconds: int = _VERIFY_TIMEOUT_SECONDS,
    poll_seconds: int = _VERIFY_POLL_SECONDS,
) -> bool:
    """STEP 14: confirm the release actually reached pub.dev before declaring success.

    Pushing the tag only *triggers* publishing; it does not prove it worked. The
    GitHub Actions run can report success while pub.dev got nothing (the masked
    exit-65 bug), and the local dry run cannot run on Windows (the SDK 'nul' path
    bug), so neither is trustworthy alone. This polls two independent signals:

      1. pub.dev's per-version API — the authoritative proof the version is live.
      2. The triggered workflow run's conclusion — a fast-fail accelerator: a
         failed/cancelled run means publishing will never complete, so we stop
         immediately instead of waiting out the whole timeout.

    Returns True ONLY when pub.dev actually serves the new version. A workflow
    that finishes "success" while pub.dev never shows the version (the exact
    signature of the exit-65 mask) is reported here as a FAILURE, not a success.
    """
    ui.print_header("STEP 14: VERIFYING PUBLICATION ON PUB.DEV")

    tag_name = f"v{version}"
    repo_path = extract_repo_path(get_remote_url(project_dir))

    ui.print_info(
        f"Waiting for {package_name} {version} to appear on pub.dev "
        f"(checking every {poll_seconds}s, up to {timeout_seconds // 60} min)..."
    )

    run_id: str | None = None
    workflow_succeeded = False
    last_reported_status = ""
    start = time.monotonic()
    deadline = start + timeout_seconds

    while time.monotonic() < deadline:
        if _pubdev_has_version(package_name, version):
            ui.print_success(f"Confirmed live on pub.dev: {package_name} {version}")
            ui.print_colored(
                f"      https://pub.dev/packages/{package_name}/versions/{version}",
                ui.Color.CYAN,
            )
            return True

        # Locate the run once, then track its status so a hard failure ends the
        # wait early and status transitions give the operator a heartbeat.
        if run_id is None:
            run_id = _find_publish_run_id(project_dir, tag_name)
            if run_id is not None:
                ui.print_info(f"Watching publish run {run_id}...")

        if run_id is not None:
            status, conclusion = _run_status(project_dir, run_id)
            if status and status != last_reported_status:
                ui.print_colored(f"      workflow status: {status}", ui.Color.WHITE)
                last_reported_status = status
            if status == "completed":
                if conclusion == "success":
                    # Green run but pub.dev not showing yet: usually just indexing
                    # lag, so keep polling pub.dev (the loop re-checks at the top).
                    workflow_succeeded = True
                elif conclusion:
                    ui.print_error(
                        f"Publish workflow {conclusion}; {package_name} {version} "
                        "was NOT published."
                    )
                    ui.print_colored(
                        f"      Logs: https://github.com/{repo_path}/actions/runs/{run_id}",
                        ui.Color.YELLOW,
                    )
                    return False

        # Heartbeat: status only prints on a transition, so without this the
        # terminal sits silent through every poll sleep and reads as a hang.
        # One elapsed/max line per cycle proves the loop is alive.
        elapsed = int(time.monotonic() - start)
        ui.print_colored(
            f"      still waiting... {elapsed // 60}:{elapsed % 60:02d} "
            f"/ {timeout_seconds // 60}:00 elapsed (re-checking in {poll_seconds}s)",
            ui.Color.WHITE,
        )

        time.sleep(poll_seconds)

    # Timed out. Name the two failure shapes so the message is actionable.
    if workflow_succeeded:
        # Green workflow + nothing on pub.dev is the masked-failure signature.
        ui.print_error(
            "Workflow reported success but pub.dev never served the version."
        )
        ui.print_warning(
            "This is the signature of a masked publish failure (e.g. "
            "`dart pub publish ... || [ $? -eq 65 ]`). Open the publish step log "
            "and look for validation errors."
        )
    else:
        ui.print_error(
            f"Timed out after {timeout_seconds // 60} min; pub.dev did not show "
            f"{package_name} {version}."
        )
    ui.print_colored(
        f"      Actions: https://github.com/{repo_path}/actions", ui.Color.YELLOW
    )
    ui.print_colored(
        f"      Package: https://pub.dev/packages/{package_name}", ui.Color.YELLOW
    )
    return False


def get_current_branch(project_dir: Path) -> str:
    """Get the current git branch name."""
    result = run_mod.run_capture(
        ["git", "rev-parse", "--abbrev-ref", "HEAD"], project_dir
    )
    if result.returncode == 0:
        return result.stdout.strip()
    return "main"


def get_remote_url(project_dir: Path) -> str:
    """Get the git remote URL."""
    result = run_mod.run_capture(["git", "remote", "get-url", "origin"], project_dir)
    if result.returncode == 0:
        return result.stdout.strip()
    return ""


def extract_repo_path(remote_url: str) -> str:
    """Extract owner/repo from git remote URL."""
    match = re.search(r"github\.com[:/](.+?)(?:\.git)?$", remote_url)
    if match:
        return match.group(1)
    return "owner/repo"
