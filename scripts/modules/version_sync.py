"""Keep every release version field in step, raising lagging ones, never lowering.

The Dart package and the VS Code extension ship under ONE version. This module is
the single place that knows which files carry it (pubspec.yaml,
extension/package.json and the two root fields of extension/package-lock.json),
how versions are ordered, and how to rewrite just the version value.
"""

from __future__ import annotations

import json
import re
from json.decoder import scanstring
from pathlib import Path

from . import ui

PUBSPEC = "pubspec.yaml"
PACKAGE_JSON = "extension/package.json"
PACKAGE_LOCK = "extension/package-lock.json"

# JSON files and the key paths holding the release version. The lock file repeats
# it in packages[""]; dependency entries have their own versions and must never match.
_JSON_FIELDS = (
    (PACKAGE_JSON, (("version",),)),
    (PACKAGE_LOCK, (("version",), ("packages", "", "version"))),
)

# MAJOR.MINOR.PATCH with the optional semver pre-release and build suffixes.
VERSION_PATTERN = r"\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?"

# The whole pubspec value is captured, suffix included, so a rewrite cannot leave
# a stale "-dev" or "+3" glued onto the new number.
_PUBSPEC_VALUE = re.compile(r"^version:[ \t]*[\"']?(" + VERSION_PATTERN + r")", re.MULTILINE)

# JSON insignificant whitespace, plus a BOM that some Windows editors prepend.
_JSON_SPACE = " \t\r\n﻿"


class Field:
    """One version value inside one file: where it is and what it currently says."""

    def __init__(self, name: str, label: str, span: tuple[int, int], value: str) -> None:
        self.name = name  # project-relative file path
        self.label = label  # human-readable field name for messages
        self.span = span  # offsets of the bare value (no quotes) in the file text
        self.value = value


def precedence(version: str) -> tuple:
    """Sort key following semver precedence; ValueError for a non-version.

    Numbers compare numerically (2.10.0 > 2.9.0), a pre-release sorts below its
    release, and build metadata is ignored.
    """
    if not re.fullmatch(VERSION_PATTERN, version):
        raise ValueError(f"'{version}' is not a semantic version")
    core, _, pre = version.split("+")[0].partition("-")
    numbers = tuple(int(part) for part in core.split("."))
    # Numeric identifiers rank below alphanumeric ones and compare as integers.
    ids = tuple((0, int(i), "") if i.isdigit() else (1, 0, i) for i in pre.split("."))
    # The middle flag puts every pre-release (0) below the plain release (1).
    return (numbers, 0, ids) if pre else (numbers, 1, ())


def read_text(path: Path) -> str:
    """Read without newline translation, so a rewrite keeps the original endings."""
    return path.read_bytes().decode("utf-8")


def _skip(text: str, pos: int, extra: str = "") -> int:
    """Advance past whitespace (and any `extra` punctuation) from `pos`."""
    while pos < len(text) and text[pos] in _JSON_SPACE + extra:
        pos += 1
    return pos


def _json_span(text: str, keys: tuple[str, ...], pos: int = 0) -> tuple[int, int] | None:
    """Offsets of the string value at `keys` in valid JSON text, or None if absent.

    WHY a walk instead of a regex or re-serializing: "version" also appears in
    nested objects, and json.dumps would reformat the whole file.
    """
    pos = _skip(text, pos)
    if text[pos] != "{":
        return None
    pos = _skip(text, pos + 1)
    while text[pos] != "}":
        key, pos = scanstring(text, pos + 1)
        pos = _skip(text, pos, ":")
        if key == keys[0]:
            if len(keys) > 1:
                return _json_span(text, keys[1:], pos)
            if text[pos] != '"':
                return None
            end = scanstring(text, pos + 1)[1]
            return pos + 1, end - 1
        # Not the wanted key: let the decoder jump over its whole value.
        pos = _skip(text, json.JSONDecoder().raw_decode(text, pos)[1], ",")
    return None


def _json_fields(project_dir: Path, name: str, paths: tuple) -> list[Field]:
    """Version fields of one JSON file; empty when the file does not exist."""
    path = project_dir / name
    if not path.is_file():
        return []
    text = read_text(path)
    # Validate first (BOM removed) so the walker only ever sees well-formed JSON.
    json.loads(text.lstrip("﻿"))
    found = []
    for keys in paths:
        span = _json_span(text, keys)
        label = "version" if len(keys) == 1 else 'packages[""].version'
        if span:
            found.append(Field(name, label, span, text[span[0]:span[1]]))
        elif name == PACKAGE_JSON:
            # The manifest cannot ship without it; older lock formats may omit it.
            raise ValueError(f"{name} has no version field")
    return found


def read_fields(project_dir: Path) -> list[Field]:
    """Every release version field present in the project, pubspec.yaml first."""
    match = _PUBSPEC_VALUE.search(read_text(project_dir / PUBSPEC))
    if not match:
        raise ValueError(f"Could not find version in {PUBSPEC}")
    fields = [Field(PUBSPEC, "version", match.span(1), match.group(1))]
    for name, paths in _JSON_FIELDS:
        fields += _json_fields(project_dir, name, paths)
    return fields


def highest_version(project_dir: Path, changelog_version: str) -> str:
    """The highest of the changelog version and every file version.

    The changelog value wins ties, so equal-precedence spellings that differ only
    in build metadata resolve to the release heading.
    """
    return max([changelog_version, *(f.value for f in read_fields(project_dir))],
               key=precedence)


def raise_versions(project_dir: Path, target: str) -> list[str]:
    """Rewrite every field lower than `target`; return the names of changed files.

    Fields at or above `target` are left alone, so nothing is ever downgraded.
    All files are read before any is written, so a malformed one changes nothing.
    """
    lagging = [f for f in read_fields(project_dir) if precedence(f.value) < precedence(target)]
    changed = list(dict.fromkeys(f.name for f in lagging))
    for name in changed:
        path = project_dir / name
        text = read_text(path)
        mine = [f for f in lagging if f.name == name]
        # Back to front, so earlier offsets stay valid after each replacement.
        for field in sorted(mine, key=lambda f: f.span, reverse=True):
            text = text[:field.span[0]] + target + text[field.span[1]:]
        path.write_bytes(text.encode("utf-8"))
        detail = ", ".join(f"{f.label} {f.value} -> {target}" for f in mine)
        ui.print_success(f"{name}: {detail}")
    return changed
