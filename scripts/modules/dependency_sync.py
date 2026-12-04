"""Keep dependency constraints consistent with the root pubspec at release time.

The example app's shared constraints are raised to the root's, and every runtime
dependency change since the previous tag must be named in the release's
CHANGELOG section, because it changes what users resolve.
"""

from __future__ import annotations

import re
import subprocess
from collections.abc import Iterator
from pathlib import Path

from . import ui
from . import version_changelog as vc
from . import version_sync

EXAMPLE_PUBSPEC = "example/pubspec.yaml"
RUNTIME = "dependencies"
# Sections whose shared entries are synced; dependency_overrides is deliberately
# local to each pubspec and never copied.
_SECTIONS = (RUNTIME, "dev_dependencies")

# One "  name: value # comment" line; the value span excludes the comment.
_ENTRY = re.compile(r"^([ \t]+)([A-Za-z_]\w*)[ \t]*:[ \t]*([^#\r\n]*?)[ \t]*(?:#.*)?$")
# The lower bound of a caret, ">=" or exact constraint. Forms without a leading
# lower bound ("any", "<2.0.0") deliberately do not match.
_FLOOR = re.compile(r"^(?:\^|>=[ \t]*)?(" + version_sync.VERSION_PATTERN + r")")


class Dependency:
    """One entry of a dependency section: its spec and where a scalar one sits."""

    def __init__(self, spec: str, span: tuple[int, int] | None) -> None:
        self.spec = spec  # unquoted constraint, or the joined lines of a block
        self.span = span  # offsets of the raw scalar value; None for blocks


def _section_lines(text: str, section: str) -> Iterator[tuple[int, str]]:
    """(offset, line) for each meaningful line inside a top-level section."""
    inside, offset = False, 0
    for line in text.splitlines(keepends=True):
        start, offset = offset, offset + len(line)
        bare = line.strip()
        # Blank and comment lines never open or close a section.
        if not bare or bare.startswith("#"):
            continue
        # Any unindented line is a top-level key: it opens or closes the section.
        if not line[0].isspace():
            inside = bare.split("#")[0].strip() == f"{section}:"
        elif inside:
            yield start, line.rstrip("\r\n")


def read_section(text: str, section: str) -> dict[str, Dependency]:
    """Parse one top-level dependency section of pubspec text.

    WHY by hand: the publish scripts use only the standard library, and a
    span-based read lets a rewrite keep comments, quoting and line endings.
    """
    found: dict[str, Dependency] = {}
    indent, current = 0, ""
    for start, line in _section_lines(text, section):
        depth = len(line) - len(line.lstrip())
        # The first entry fixes the indent; anything deeper belongs to a block.
        indent = indent or depth
        if depth > indent:
            found[current].spec += f" {line.strip()}"
            continue
        match = _ENTRY.match(line)
        if match:
            current = match.group(2)
            found[current] = _dependency(match, start)
    return found


def _dependency(match: re.Match[str], line_start: int) -> Dependency:
    """Build a Dependency from a matched entry line."""
    raw = match.group(3)
    # An empty value introduces a block (sdk, git, path); there is no scalar span.
    if not raw:
        return Dependency("", None)
    span = (line_start + match.start(3), line_start + match.end(3))
    return Dependency(raw.strip("\"'"), span)


def _is_older(spec: str, root_spec: str) -> bool:
    """True when `spec` has a lower minimum version than `root_spec`.

    Anything without a readable minimum is left alone rather than guessed at.
    """
    mine, theirs = _FLOOR.match(spec), _FLOOR.match(root_spec)
    if not mine or not theirs:
        return False
    return version_sync.precedence(mine.group(1)) < version_sync.precedence(theirs.group(1))


def _lagging(root_text: str, example_text: str) -> list[tuple[str, Dependency, str]]:
    """(name, example entry, root spec) for every shared constraint that is behind."""
    root: dict[str, Dependency] = {}
    # Runtime goes last so it wins when a name appears in both root sections.
    for section in reversed(_SECTIONS):
        root.update(read_section(root_text, section))
    behind = []
    for section in _SECTIONS:
        for name, entry in read_section(example_text, section).items():
            if name in root and entry.span and _is_older(entry.spec, root[name].spec):
                behind.append((name, entry, root[name].spec))
    return behind


def sync_example_constraints(project_dir: Path) -> list[str]:
    """Raise lagging shared constraints in the example pubspec; return their names.

    Nothing is ever lowered. A project without an example app is a no-op.
    """
    path = project_dir / EXAMPLE_PUBSPEC
    if not path.is_file():
        return []
    root_text = version_sync.read_text(project_dir / version_sync.PUBSPEC)
    text = version_sync.read_text(path)
    behind = _lagging(root_text, text)
    # Back to front, so earlier offsets stay valid after each replacement.
    for name, entry, spec in sorted(behind, key=lambda b: b[1].span, reverse=True):
        # A bare ">=..." would parse as a YAML block scalar, so ranges are quoted.
        value = spec if spec.startswith("^") or spec[0].isdigit() else f"'{spec}'"
        text = text[:entry.span[0]] + value + text[entry.span[1]:]
        ui.print_success(f"{EXAMPLE_PUBSPEC}: {name} {entry.spec} -> {spec}")
    if behind:
        path.write_bytes(text.encode("utf-8"))
    return [name for name, _, _ in behind]


def _git(project_dir: Path, *args: str) -> str:
    """Run git and return stdout; RuntimeError on failure.

    WHY raise: treating a failed lookup as "no changes" would pass the check
    without having checked anything.
    """
    result = subprocess.run(
        ["git", *args], cwd=project_dir, capture_output=True, text=True,
        stdin=subprocess.DEVNULL, encoding="utf-8", errors="replace",
    )
    if result.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)} failed: {result.stderr.strip()}")
    return result.stdout


def previous_release_tag(project_dir: Path, version: str) -> str | None:
    """The highest vX.Y.Z tag below `version`, or None for a first release.

    Strictly below, so a local tag left by a half-finished run of this same
    version never becomes the baseline.
    """
    limit = version_sync.precedence(version)
    tags = [t for t in _git(project_dir, "tag", "-l", "v*").split()
            if re.fullmatch("v" + version_sync.VERSION_PATTERN, t)
            and version_sync.precedence(t[1:]) < limit]
    return max(tags, key=lambda t: version_sync.precedence(t[1:]), default=None)


def runtime_changes(old_text: str, new_text: str) -> dict[str, tuple[str | None, str | None]]:
    """{name: (old spec, new spec)} for added, removed and changed runtime deps."""
    old = {n: d.spec for n, d in read_section(old_text, RUNTIME).items()}
    new = {n: d.spec for n, d in read_section(new_text, RUNTIME).items()}
    return {n: (old.get(n), new.get(n))
            for n in sorted(old.keys() | new.keys()) if old.get(n) != new.get(n)}


def _is_mentioned(body: str, name: str, spec: str | None) -> bool:
    """True when one changelog line reports this dependency change.

    WHY stricter than finding the name: "characters", "collection" and "meta"
    are ordinary words. A versioned change needs the name and the new minimum
    version on one line; a removal or sdk/git/path change needs the name in
    backticks.
    """
    floor = _FLOOR.match(spec or "")
    if not floor:
        return f"`{name}`" in body
    word = re.compile(rf"(?<![\w-]){re.escape(name)}(?![\w-])")
    # Digits and dots may not extend the version: 1.2.0 must not match 11.2.0.
    number = re.compile(rf"(?<![\d.]){re.escape(floor.group(1))}(?!\.?\d)")
    return any(word.search(line) and number.search(line) for line in body.splitlines())


def unmentioned_changes(project_dir: Path, version: str) -> list[str]:
    """Describe each runtime dependency change the release section leaves out."""
    tag = previous_release_tag(project_dir, version)
    if tag is None:
        return []
    old_text = _git(project_dir, "show", f"{tag}:{version_sync.PUBSPEC}")
    new_text = version_sync.read_text(project_dir / version_sync.PUBSPEC)
    # An absent section reads as empty, so every change is then reported.
    body = vc.validate_changelog_version(project_dir, version) or ""
    return [f"`{name}`: {old or 'not present'} -> {new or 'removed'} (since {tag})"
            for name, (old, new) in runtime_changes(old_text, new_text).items()
            if not _is_mentioned(body, name, new)]
