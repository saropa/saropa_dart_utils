"""Pure parsing and matching logic for check_stale_ignores.py (no I/O)."""

import json
import re
import subprocess
from dataclasses import dataclass, replace

from modules.dart_comments import comment_columns

# Only ids carrying this prefix are certain to be saropa_lints rules; bare ids
# can belong to the Dart analyzer, so they are left alone.
PREFIX = "saropa_lints/"

# The colon must follow the keyword so prose such as "ignored:" never matches.
DIRECTIVE = re.compile(r"//\s*(ignore|ignore_for_file)\s*:[ \t]*")

# One id, followed only by a comma, space or end of line, so "type=lint" and
# words inside a "-- reason" are never read as ids.
ID = re.compile(r"[ \t]*((?:[A-Za-z_][\w-]*/)?[A-Za-z_][\w-]*)(?=[,\s]|$)[ \t]*")

# Scanner stderr text that means some file or rule was not fully covered.
INCOMPLETE = ("Skipping", "stopping early", "stopped early", '" failed on ')


class ScanError(RuntimeError):
    """The scan cannot be trusted, so no ignore may be judged from it."""


@dataclass(frozen=True)
class Entry:
    """One saropa_lints rule named by one ignore comment."""

    path: str
    line: int
    rule: str
    # Lines the comment can suppress; None means the whole file.
    covers: frozenset | None


def parse_ids(text: str) -> tuple[list[str], str]:
    """Split directive text into its leading id list and the untouched rest."""
    ids, pos, end = [], 0, 0
    while match := ID.match(text, pos):
        ids.append(match[1])
        pos, end = match.end(), match.end(1)
        # Anything but a comma ends the list.
        if not text.startswith(",", pos):
            break
        pos += 1
    return ids, text[end:]


def find_directive(line: str, comment: int | None) -> re.Match | None:
    """Return the ignore directive in the line comment starting at comment."""
    # No real comment, or dartdoc, whose examples show directives without
    # being directives.
    if comment is None or line.startswith("///", comment):
        return None
    return DIRECTIVE.search(line, comment)


def covered_lines(lines: list[str], index: int) -> frozenset:
    """1-based lines a line-level ignore at lines[index] can suppress."""
    # An inline comment covers only its own line.
    if not lines[index].lstrip().startswith("//"):
        return frozenset({index + 1})
    covered = set()
    # A standalone comment reaches the next code line; stacked comments and
    # annotations sit between it and the node the finding is reported on.
    for i in range(index + 1, len(lines)):
        covered.add(i + 1)
        if not lines[i].lstrip().startswith(("//", "@")):
            break
    return frozenset(covered)


def rewrite_line(line: str, match: re.Match) -> str:
    """Remove saropa_lints ids from a directive, keeping every other id."""
    ids, rest = parse_ids(line[match.end() :])
    keep = [i for i in ids if not i.startswith(PREFIX)]
    if keep:
        return line[: match.end()] + ", ".join(keep) + rest
    # An empty comment keeps line numbers and comment placement unchanged.
    return line[: match.start()] + "//"


def strip_file(path: str, content: str) -> tuple[str, list[Entry]]:
    """Return content without saropa_lints ignores, plus what was removed."""
    lines = content.split("\n")
    output, entries = list(lines), []
    for index, column in comment_columns(content).items():
        line = lines[index].rstrip("\r")
        match = find_directive(line, column)
        found = _entries(path, lines, (index, match)) if match else []
        # Lines naming no saropa_lints rule stay byte-for-byte identical.
        if not found:
            continue
        entries += found
        output[index] = rewrite_line(line, match) + lines[index][len(line) :]
    return "\n".join(output), entries


def _entries(path: str, lines: list[str], directive: tuple) -> list[Entry]:
    """Entries for the saropa_lints ids in one (line index, match) directive."""
    index, match = directive
    ids = parse_ids(lines[index].rstrip("\r")[match.end() :])[0]
    covers = None if match[1] == "ignore_for_file" else covered_lines(lines, index)
    return [
        Entry(path, index + 1, i.removeprefix(PREFIX), covers)
        for i in ids
        if i.startswith(PREFIX)
    ]


def resolve_rules(entries: list[Entry], catalog: dict) -> tuple[list, list]:
    """Split entries into known (under the canonical rule name) and unknown.

    catalog holds "rules" (current names) and "aliases" (alias to name).
    """
    rules, known, unknown = set(catalog["rules"]), [], []
    for entry in entries:
        # The scanner accepts hyphens in a current name, but an alias only as
        # spelled.
        name = entry.rule.replace("-", "_")
        name = name if name in rules else catalog["aliases"].get(entry.rule)
        if name is None:
            unknown.append(entry)
        else:
            known.append(replace(entry, rule=name))
    return known, unknown


def build_config(rules: set[str]) -> str:
    """analysis_options.yaml enabling exactly the rules named by ignores."""
    body = "".join(f"      {rule}: true\n" for rule in sorted(rules))
    return f"plugins:\n  saropa_lints:\n    diagnostics:\n{body}"


def read_findings(done: subprocess.CompletedProcess, rule_count: int) -> list[dict]:
    """Validate one scan run and return its findings, or raise ScanError."""
    err = done.stderr
    # 0 is clean and 1 is findings; anything else is a failed or partial scan.
    if done.returncode not in (0, 1):
        raise ScanError(f"scan exited {done.returncode}:\n{err}")
    loaded = re.search(r"Loaded (\d+) rules", err)
    # A rule that was not loaded stays silent, which would look like "stale".
    if loaded is None or int(loaded[1]) != rule_count:
        raise ScanError(f"expected {rule_count} rules to be enabled:\n{err}")
    if any(marker in err for marker in INCOMPLETE):
        raise ScanError(f"scan was incomplete:\n{err}")
    try:
        return json.loads(done.stdout[done.stdout.index("{") :])["diagnostics"]
    except (ValueError, KeyError) as error:
        raise ScanError(f"no JSON report from scan: {error}\n{err}") from error


def classify(entries: list[Entry], findings: set[tuple]) -> dict[str, list[Entry]]:
    """Sort entries into live, stale and uncertain.

    findings holds (path, rule, line) from the scan of the stripped copy.
    """
    result = {"live": [], "stale": [], "uncertain": []}
    for entry in entries:
        lines = {n for p, r, n in findings if (p, r) == (entry.path, entry.rule)}
        if lines and (entry.covers is None or lines & entry.covers):
            result["live"].append(entry)
            continue
        # A finding no comment accounts for may be this entry's, reported
        # further down a multi-line statement, so staleness is not proven.
        loose = lines - _claimed(entries, entry)
        result["uncertain" if loose else "stale"].append(entry)
    return result


def _claimed(entries: list[Entry], like: Entry) -> set[int]:
    """Lines covered by any line-level entry for the same file and rule."""
    same = (e for e in entries if (e.path, e.rule) == (like.path, like.rule))
    return {n for e in same for n in (e.covers or ())}
