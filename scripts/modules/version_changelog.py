"""Version and CHANGELOG parsing and updates."""

import re
from datetime import datetime
from pathlib import Path

from . import ui

# Single source of truth for the changelog web pages. Changelogs link only to
# saropa.com, so it stays the one original that mirrors (GitHub, pub.dev) point
# back to. Current-major releases are anchored on this page; older majors live
# under `<base><N>.x/`.
CHANGELOG_URL_BASE = "https://saropa.com/developers/saropa-dart-utils/changelog/"

# Former per-release link target. Kept only so a stale GitHub `[log]` link in a
# release section is recognized and replaced; nothing ever emits it.
_LEGACY_LOG_LINK_BASE = "https://github.com/saropa/saropa_dart_utils/blob/"


def changelog_url(version: str, current_major: int) -> str:
    """Build the saropa.com URL for one release.

    The anchor is the version with dots turned into hyphens and a `+N` build
    suffix turned into `-build-N` (`1.0.8+1` -> `#v1-0-8-build-1`). A major
    older than `current_major` lives on its `N.x/` page.
    """
    # Only the leading component is needed; parse_version would choke on `+N`.
    major = int(version.split(".")[0])
    # Only older majors move to a sub-page; the current one stays on the base.
    page = f"{major}.x/" if major < current_major else ""
    anchor = version.replace(".", "-").replace("+", "-build-")
    return f"{CHANGELOG_URL_BASE}{page}#v{anchor}"


def parse_version(version: str) -> tuple[int, int, int]:
    """Parse a version string into (major, minor, patch) tuple."""
    parts = version.split(".")
    return int(parts[0]), int(parts[1]), int(parts[2])


_BOM = "\ufeff"


def read_changelog(path: Path) -> tuple[str, bool]:
    """Read a changelog exactly as stored; return (text, had_utf8_bom).

    WHY: default text mode normalizes CRLF to LF on read, and write_text then
    emits CRLF on Windows, rewriting every line ending. newline="" keeps the
    bytes' line endings (and final-newline state) intact. The BOM is split off
    so a header on the first line still matches `^`; write_changelog restores it.
    """
    with path.open(encoding="utf-8", newline="") as handle:
        text = handle.read()
    if text.startswith(_BOM):
        return text[len(_BOM):], True
    return text, False


def write_changelog(path: Path, text: str, bom: bool = False) -> None:
    """Write text back without newline translation, restoring a stripped BOM."""
    with path.open("w", encoding="utf-8", newline="") as handle:
        handle.write(_BOM + text if bom else text)


def has_unreleased_section(changelog_path: Path) -> bool:
    """Check if CHANGELOG.md has an [Unreleased] section."""
    content, _ = read_changelog(changelog_path)
    return bool(re.search(r"##\s*\[Unreleased\]", content, re.IGNORECASE))


def bump_patch_version(version: str) -> str:
    """Bump the patch component of a semantic version string."""
    major, minor, patch = parse_version(version)
    return f"{major}.{minor}.{patch + 1}"


def bump_minor_version(version: str) -> str:
    """Bump the minor component (resets patch to 0)."""
    major, minor, _ = parse_version(version)
    return f"{major}.{minor + 1}.0"


def bump_major_version(version: str) -> str:
    """Bump the major component (resets minor and patch to 0)."""
    major, _, _ = parse_version(version)
    return f"{major + 1}.0.0"


def update_changelog_unreleased(changelog_path: Path, new_version: str) -> None:
    """Replace [Unreleased] header with versioned header and today's date."""
    content, bom = read_changelog(changelog_path)
    today = datetime.now().strftime("%Y-%m-%d")
    updated = re.sub(
        r"(##\s*)\[Unreleased\]",
        rf"\g<1>[{new_version}] - {today}",
        content,
        count=1,
        flags=re.IGNORECASE,
    )
    write_changelog(changelog_path, updated, bom)


# Single source of truth for the "not shipped yet" words authors put in a
# version header's date slot. Matched case-insensitively; a space matches any
# run of spaces/tabs. Add new placeholder wording here and nowhere else.
PLACEHOLDER_WORDS: tuple[str, ...] = (
    "unreleased",
    "pending",
    "draft",
    "wip",
    "tbd",
    "in progress",
    "in-progress",
    "upcoming",
    "next",
    "not released",
    "not yet released",
    "coming soon",
)

# Separators that may precede a placeholder: hyphen, en dash, em dash, colon, pipe.
_PLACEHOLDER_SEPARATORS = "-\u2013\u2014:|"


def _placeholder_pattern() -> str:
    """Build the regex alternation for PLACEHOLDER_WORDS (longest first)."""
    # Longest first so "not yet released" is tried before any shorter prefix.
    words = sorted(PLACEHOLDER_WORDS, key=len, reverse=True)
    # re.escape turns a space into "\ "; widen it to tolerate extra whitespace.
    return "|".join(re.escape(w).replace(r"\ ", r"[ \t]+") for w in words)


def _suffix_pattern(version: str) -> re.Pattern[str]:
    """Compile the header-suffix matcher for one version.

    Group 1 is the header up to and including the version (kept verbatim);
    group 2 is the placeholder run that gets removed. Two shapes are handled:
    a separated word (`- Unreleased`, `: WIP`, `| TBD`) and a wrapped word
    (`(Unreleased)`, `[WIP]`, optionally after a separator).
    """
    words = _placeholder_pattern()
    seps = re.escape(_PLACEHOLDER_SEPARATORS)
    # The lookahead keeps a trailing real date (`Unreleased - 2026-01-01`) and
    # stops a word from matching as a prefix of a longer one ("Nextgen").
    # Only a dash or end of line may follow: `:`/`|` after the word would mean a
    # real title ("- Next: Plugin API") and must not be mangled. `\r?` lets a
    # CRLF file match because the file is read without newline translation.
    dashes = r"\-\u2013\u2014"
    separated = rf"[ \t]*[{seps}][ \t]*(?:{words})(?=[ \t]*(?:[{dashes}]|\r?$))"
    wrapped = rf"[ \t]*(?:[{seps}][ \t]*)?[(\[][ \t]*(?:{words})[ \t]*[)\]]"
    # `^` + MULTILINE anchors to a real header line, so body text never matches;
    # the version is escaped so only the release being published is touched.
    return re.compile(
        rf"^(##[ \t]*\[?{re.escape(version)}\]?)({separated}|{wrapped})(?:[ \t]+(?=\r?$))?",
        re.IGNORECASE | re.MULTILINE,
    )


def strip_unreleased_suffix(changelog_path: Path, version: str) -> bool:
    """Remove a placeholder suffix ("- Unreleased", "(WIP)", ...) from a header.

    This handles a header shape distinct from `## [Unreleased]` (covered by
    `has_unreleased_section`/`update_changelog_unreleased`): the in-flight
    section is written as `## [1.1.1] - Unreleased`, where a placeholder word
    sits in the date slot. `get_latest_changelog_version` reads `1.1.1`
    straight through that suffix, so without this step the placeholder reaches
    pub.dev and labels a shipped release as unreleased. Any word in
    PLACEHOLDER_WORDS counts, after `- – — : |` or wrapped in () or [].

    Targets only the header for `version`: other versions, body text, bare
    `## [Unreleased]` and real dates are untouched, and anything after the
    placeholder (such as a real date) stays. Returns True when one was removed.
    """
    # read/write_changelog keep CRLF/LF and any BOM exactly as authored.
    content, bom = read_changelog(changelog_path)
    # Replace the whole match with group 1 (header up to the version); the
    # optional end-of-line whitespace in the pattern drops stray trailing
    # spaces only when nothing (e.g. a real date) follows; newline kept.
    updated, count = _suffix_pattern(version).subn(r"\g<1>", content, count=1)
    if count == 0:
        return False
    write_changelog(changelog_path, updated, bom)
    return True


def get_package_name(pubspec_path: Path) -> str:
    """Read package name from pubspec.yaml."""
    content = pubspec_path.read_text(encoding="utf-8")
    match = re.search(r"^name:\s*(.+)$", content, re.MULTILINE)
    if not match:
        raise ValueError("Could not find name in pubspec.yaml")
    return match.group(1).strip()


def get_latest_changelog_version(changelog_path: Path) -> str | None:
    """Extract the latest version from CHANGELOG.md."""
    if not changelog_path.exists():
        return None

    content, _ = read_changelog(changelog_path)
    match = re.search(r"##\s*\[?(\d+\.\d+\.\d+)\]?", content)
    if match:
        return match.group(1)
    return None


def validate_changelog_version(project_dir: Path, version: str) -> str | None:
    """Validate version exists in CHANGELOG and extract release notes."""
    changelog_path = project_dir / "CHANGELOG.md"

    if not changelog_path.exists():
        return None

    content, _ = read_changelog(changelog_path)
    version_pattern = rf"##\s*\[?{re.escape(version)}\]?"
    if not re.search(version_pattern, content):
        return None

    pattern = rf"(?s)##\s*\[?{re.escape(version)}\]?[^\n]*\n(.*?)(?=##\s*\[?\d+\.\d+\.\d+|$)"
    match = re.search(pattern, content)

    if match:
        return match.group(1).strip()
    return ""


def _release_section_bounds(content: str, version: str) -> tuple[int, int] | None:
    """Locate a version's section body within the raw CHANGELOG text.

    Returns (start, end) offsets spanning from just after the `## [version]`
    header line up to the next `## ` header (any version) or EOF, or None when
    the header is absent. The body is what carries the intro line, the log
    link, and the `### Added` / `### Fixed` subsections.
    """
    header = re.search(
        rf"##\s*\[?{re.escape(version)}\]?[^\n]*\n", content
    )
    if not header:
        return None
    start = header.end()
    # The next top-level `## ` header ends this section; nothing below it belongs
    # to `version`. Match a leading newline so a `##` mid-line cannot false-trip.
    nxt = re.search(r"\n##\s", content[start:])
    end = start + nxt.start() if nxt else len(content)
    return start, end


def has_release_intro(changelog_path: Path, version: str) -> bool:
    """Report whether a version's section opens with a plain-language intro.

    The maintenance note requires one casual, human-facing line before the
    `### Added` / `### Changed` subsections. We scan the section head (above the
    first `###`) for a non-empty line that is neither the `[log]` link nor a
    bullet — that line is the intro. Returns False when the section is missing
    or contains only the log link / bullets.
    """
    if not changelog_path.exists():
        return False

    content, _ = read_changelog(changelog_path)
    bounds = _release_section_bounds(content, version)
    if bounds is None:
        return False

    body = content[bounds[0] : bounds[1]]
    # Only the text above the first `### ` subsection can hold the intro.
    sub = re.search(r"\n###\s", body)
    head = body[: sub.start()] if sub else body

    for line in head.splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        # The log link and bullet entries are not the human intro line.
        if stripped.startswith("[log]"):
            continue
        if stripped.startswith(("-", "*")):
            continue
        return True
    return False


def _current_major(content: str, version: str) -> int:
    """Return the newest major among `version` and the version headers.

    Looking at the headers too keeps a patch to an older section from being
    treated as if its major were the current one.
    """
    headers = re.findall(r"^##\s*\[?(\d+)\.\d+\.\d+", content, re.MULTILINE)
    return max([int(version.split(".")[0]), *map(int, headers)])


def update_log_link(changelog_path: Path, version: str) -> bool:
    """Pin a version's `[log]` link to its saropa.com anchor, in place.

    [Unreleased] ships the link without an anchor; once the section is
    versioned it must point at that release. A legacy GitHub link is replaced
    as well. Returns False when the section has no log link (a wholly missing
    link is the caller's to flag, not silently inserted).
    """
    if not changelog_path.exists():
        return False

    content, bom = read_changelog(changelog_path)
    bounds = _release_section_bounds(content, version)
    if bounds is None:
        return False

    start, end = bounds
    body = content[start:end]
    url = changelog_url(version, _current_major(content, version))
    correct = f"[log]({url})"
    # Only our own changelog targets are rewritten, so an unrelated link that
    # happens to be labelled "log" inside an entry is never clobbered.
    bases = "|".join(map(re.escape, (CHANGELOG_URL_BASE, _LEGACY_LOG_LINK_BASE)))
    pattern = rf"\[log\]\((?:{bases})[^)]*\)"
    new_body, count = re.subn(pattern, correct, body, count=1)
    if count == 0:
        return False

    # Skip the write when already correct, to leave the file untouched.
    if new_body != body:
        content = content[:start] + new_body + content[end:]
        write_changelog(changelog_path, content, bom)
    return True


def retarget_old_major_links(project_dir: Path, version: str) -> list[str]:
    """Move links for majors older than `version`'s onto their `N.x/` pages.

    Releasing a new major turns every current-page anchor of the previous one
    into a dead link, so both changelog files are swept on each publish (a
    no-op otherwise). Returns the names of the files that changed.
    """
    current_major = parse_version(version)[0]
    # Matches only current-page anchors; links already under `N.x/` do not
    # match, which makes the sweep safe to repeat.
    pattern = (
        re.escape(CHANGELOG_URL_BASE) + r"#v(\d+)-(\d+)-(\d+)(?:-build-(\d+))?"
    )

    def retarget(match: re.Match[str]) -> str:
        # Rebuild the version string (with any `+N`) from the anchor parts.
        major, minor, patch, build = match.groups()
        suffix = f"+{build}" if build else ""
        return changelog_url(f"{major}.{minor}.{patch}{suffix}", current_major)

    changed = []
    for name in ("CHANGELOG.md", "CHANGELOG_HISTORY.md"):
        path = project_dir / name
        # The history archive is optional.
        if not path.exists():
            continue
        content, bom = read_changelog(path)
        updated = re.sub(pattern, retarget, content)
        if updated != content:
            write_changelog(path, updated, bom)
            changed.append(name)
    return changed


def display_changelog(project_dir: Path) -> str | None:
    """Display the latest changelog entry."""
    changelog_path = project_dir / "CHANGELOG.md"

    if not changelog_path.exists():
        ui.print_warning("CHANGELOG.md not found")
        return None

    content, _ = read_changelog(changelog_path)
    match = re.search(
        r"^(## \[?\d+\.\d+\.\d+\]?.*?)(?=^## |\Z)", content, re.MULTILINE | re.DOTALL
    )

    if match:
        latest_entry = match.group(1).strip()
        print()
        ui.print_colored("  CHANGELOG (latest entry):", ui.Color.WHITE)
        ui.print_colored("  " + "-" * 50, ui.Color.CYAN)
        # splitlines tolerates CRLF so no stray \r reaches the console.
        for line in latest_entry.splitlines():
            ui.print_colored(f"  {line}", ui.Color.CYAN)
        ui.print_colored("  " + "-" * 50, ui.Color.CYAN)
        print()
        return latest_entry

    ui.print_warning("Could not parse CHANGELOG.md")
    return None
