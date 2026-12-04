"""Select which test files the release script must run (delta vs. full suite).

Why: the whole suite (450+ files) is slow, and a release only needs proof that
what changed since the last release still passes. This module answers one
question: "which test files, or the full suite?". It never runs anything.
"""

from __future__ import annotations

import re
import subprocess
from dataclasses import dataclass, field
from pathlib import Path

from . import platform as platform_mod

# Any change to these invalidates every test (dependency / lint / SDK config).
FULL_SUITE_FILES = frozenset({"pubspec.yaml", "analysis_options.yaml"})
# The public barrel re-exports everything, so a change to it can affect any test.
BARREL_FILES = frozenset({"lib/saropa_dart_utils.dart"})
_EXPORT_ONLY = re.compile(r"^\s*(export\b.*|library\b.*|//.*|///.*|part\b.*)?$")


@dataclass
class Selection:
    """Outcome of delta selection: either explicit files or a full-suite reason."""

    full_reason: str | None = None  # Non-None means: run everything, and why.
    files: list[str] = field(default_factory=list)  # Posix paths relative to project.
    baseline: str = ""  # Human label of the diff base (tag or commit).


def _git(project_dir: Path, args: list[str]) -> subprocess.CompletedProcess:
    """Run a read-only git command and capture its text output."""
    return subprocess.run(
        ["git", *args],
        cwd=project_dir,
        capture_output=True,
        text=True,
        shell=platform_mod.get_shell_mode(),
        encoding="utf-8",
        errors="replace",
    )


def find_baseline(project_dir: Path) -> str | None:
    """Return the latest v* tag, else the previous commit, else None.

    Version-sorted (not alphabetical) so v2.0.0 outranks v1.6.3 and v10 > v9.
    """
    tags = _git(project_dir, ["tag", "-l", "v*", "--sort=-v:refname"])
    first = tags.stdout.split()[:1] if tags.returncode == 0 else []
    if first:
        return first[0]
    prev = _git(project_dir, ["rev-parse", "--verify", "-q", "HEAD~1"])
    return "HEAD~1" if prev.returncode == 0 else None


def changed_files(project_dir: Path, baseline: str) -> list[str] | None:
    """List files changed since `baseline`, including uncommitted and untracked.

    `git diff <base>` compares the base to the working tree, so committed and
    uncommitted tracked changes both appear; untracked files need ls-files.
    Deleted files are excluded (nothing to test). Returns None on git failure.
    """
    diff = _git(project_dir, ["diff", "--name-only", "--diff-filter=d", baseline])
    if diff.returncode != 0:
        return None
    untracked = _git(project_dir, ["ls-files", "--others", "--exclude-standard"])
    names = diff.stdout.splitlines() + untracked.stdout.splitlines()
    return sorted({n.strip().replace("\\", "/") for n in names if n.strip()})


def _is_barrel(project_dir: Path, rel: str) -> bool:
    """True for the known barrel, or any lib file made only of exports."""
    if rel in BARREL_FILES:
        return True
    path = project_dir / rel
    if not path.is_file():
        return False
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    has_export = any(ln.lstrip().startswith("export ") for ln in lines)
    return has_export and all(_EXPORT_ONLY.match(ln) for ln in lines)


def _importing_tests(project_dir: Path, lib_rel: str) -> list[str]:
    """Fallback mapping: tests that import this lib file directly by path.

    Needed because ~13% of lib files have no mirrored `_test.dart` (their tests
    live in a differently named file). Scans for `<dir>/<name>.dart` in imports.
    """
    tests = sorted((project_dir / "test").rglob("*_test.dart"))
    return _those_importing(project_dir, lib_rel, tests)


def _those_importing(project_dir: Path, lib_rel: str, tests: list[Path]) -> list[str]:
    """Return the members of `tests` that name `lib_rel` in a quoted path."""
    # A slash or an opening quote must come right before the path, so that
    # graph/tree.dart is not found inside subgraph/tree.dart.
    needle = re.compile(r"""[/'"]""" + re.escape(lib_rel[len("lib/"):]))
    hits = []
    for test in tests:
        text = test.read_text(encoding="utf-8", errors="replace")
        if needle.search(text):
            hits.append(test.relative_to(project_dir).as_posix())
    return hits


def _split_tests(project_dir: Path, lib_rel: str) -> list[str]:
    """Find the extra parts of a split test file: b_<part>_test.dart beside b_test.dart.

    A source's tests are split to respect the file-length limit. A split part
    must import the source directly (not only through a barrel or a helper), so
    a neighbor that merely shares the prefix (the test of an unrelated b_c.dart)
    is not pulled in. Only files matching the name pattern are read.
    """
    # The part of the path below lib/ mirrors the folder below test/.
    source = Path(lib_rel[len("lib/"):])
    folder = project_dir / "test" / source.parent
    # The pattern requires something between the stem and _test, which leaves
    # out the mirrored test that the caller has already selected.
    parts = sorted(folder.glob(f"{source.stem}_*_test.dart"))
    return _those_importing(project_dir, lib_rel, parts)


def map_lib_to_tests(project_dir: Path, lib_rel: str) -> list[str]:
    """Map lib/a/b.dart to test/a/b_test.dart and its parts, else to tests importing it."""
    mirrored = "test/" + lib_rel[len("lib/"):-len(".dart")] + "_test.dart"
    if (project_dir / mirrored).is_file():
        return [mirrored, *_split_tests(project_dir, lib_rel)]
    return _importing_tests(project_dir, lib_rel)


def _full(reason: str, baseline: str) -> Selection:
    """Build a full-suite selection carrying the human-readable reason."""
    return Selection(full_reason=reason, baseline=baseline)


def select_tests(project_dir: Path) -> Selection:
    """Decide delta vs. full. Empty `files` with no reason means nothing to run."""
    baseline = find_baseline(project_dir)
    if baseline is None:
        return _full("no v* tag and no previous commit to diff against", "none")
    changed = changed_files(project_dir, baseline)
    if changed is None:
        return _full(f"git diff against {baseline} failed", baseline)
    chosen: set[str] = set()
    for rel in changed:
        reason = _classify(project_dir, rel, chosen)
        if reason:
            return _full(reason, baseline)
    return Selection(files=sorted(chosen), baseline=baseline)


def _classify(project_dir: Path, rel: str, chosen: set[str]) -> str | None:
    """Add `rel`'s tests to `chosen`; return a full-suite reason if it forces one."""
    if rel in FULL_SUITE_FILES:
        return f"{rel} changed"
    if rel.startswith("test/"):
        if not rel.endswith("_test.dart"):
            # Non-test file under test/ is a shared helper/fixture: unknown users.
            return f"shared test helper/fixture changed ({rel})"
        if (project_dir / rel).is_file():
            chosen.add(rel)
        return None
    if rel.startswith("lib/") and rel.endswith(".dart"):
        if _is_barrel(project_dir, rel):
            return f"barrel/export file changed ({rel})"
        tests = map_lib_to_tests(project_dir, rel)
        if not tests:
            return f"no test file maps to changed {rel}"
        chosen.update(tests)
    return None  # Docs, tools, scripts, extension: no effect on `flutter test`.
