#!/usr/bin/env python3
"""Report saropa_lints ignore comments that no longer suppress anything.

Copies the Dart sources to a temporary directory, removes every saropa_lints
ignore there, scans that copy, and matches findings back to the removed
comments. The working tree is only read.

Exit codes: 0 nothing to fix, 1 stale or unknown-rule ignores found, 2 the
check could not run.
"""

import json
import locale
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.parse import urlparse

# The scripts import `modules.*` relative to scripts/.
sys.path.insert(0, str(Path(__file__).resolve().parent))

from modules import stale_ignores as si  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
# Folders belonging to this package; others have their own lint configuration.
SCANNED = ("lib/", "test/", "bin/")
# An ignore is live if either mode needs it: some rules fire only with resolved
# types, and some false positives appear only without them.
MODES = ((), ("--resolve",))


def dart_files() -> list[str]:
    """Tracked and new Dart files, relative to the repository root."""
    # -z lists names verbatim; without it git quotes and escapes non-ASCII ones.
    command = ["git", "ls-files", "-z", "-co", "--exclude-standard", "*.dart"]
    out = subprocess.run(command, cwd=ROOT, capture_output=True, check=True)
    names = out.stdout.decode("utf-8").split("\0")
    # A file deleted but not yet staged is still listed by git.
    return [f for f in names if f and (ROOT / f).is_file()]


def dart_command() -> str:
    """Full path of the dart launcher."""
    dart = shutil.which("dart")
    if dart is None:
        raise si.ScanError("dart is not on PATH")
    return dart


def rule_catalog() -> dict:
    """Rule names and ignore aliases of the installed saropa_lints."""
    command = [dart_command(), "run", "scripts/saropa_rule_catalog.dart"]
    done = subprocess.run(
        command, cwd=ROOT, capture_output=True,
        encoding="utf-8", errors="replace", timeout=300,
    )
    # Without the catalog every id would be reported as unknown.
    if done.returncode != 0 or "{" not in done.stdout:
        raise si.ScanError(f"cannot list saropa_lints rules:\n{done.stderr}")
    return json.loads(done.stdout[done.stdout.index("{") :])


def copy_support(target: Path) -> None:
    """Copy what the scanner needs to resolve types inside the copy."""
    config = ROOT / ".dart_tool" / "package_config.json"
    if not config.is_file():
        raise si.ScanError("no .dart_tool/package_config.json; run pub get first")
    for name in ("pubspec.yaml", "pubspec.lock", "analysis_options_custom.yaml"):
        if (ROOT / name).is_file():
            shutil.copy(ROOT / name, target / name)
    data = json.loads(config.read_text(encoding="utf-8"))
    # Relative dependency paths would break once moved; "../" is this package
    # and must keep pointing at the copy.
    for package in data["packages"]:
        uri = package["rootUri"]
        if uri != "../" and not urlparse(uri).scheme:
            package["rootUri"] = (config.parent / uri).resolve().as_uri()
    (target / ".dart_tool").mkdir()
    (target / ".dart_tool" / config.name).write_text(json.dumps(data), "utf-8")


def make_copy(target: Path) -> tuple[list[si.Entry], int]:
    """Write the stripped copy; return its entries and the unchecked count."""
    entries, unchecked = [], 0
    for name in dart_files():
        # Bytes round-trip so line endings stay exactly as in the source.
        content = (ROOT / name).read_bytes().decode("utf-8")
        stripped, found = si.strip_file(name, content)
        if not name.startswith(SCANNED):
            unchecked += len(found)
            continue
        entries += found
        (target / name).parent.mkdir(parents=True, exist_ok=True)
        (target / name).write_bytes(stripped.encode("utf-8"))
    return entries, unchecked


def scan(target: Path, entries: list[si.Entry], mode: tuple) -> set[tuple]:
    """Run one batch scan of the copy; return (path, rule, line) findings."""
    # One worker and no cap: a partial or trimmed report would look "stale".
    command = [dart_command(), "run", "saropa_lints", "scan", str(target), *mode]
    command += ["--files-from-stdin", "--strict-files", "--format", "json"]
    command += ["--jobs", "1", "--max-issues", "0"]
    done = run_scanner(command, sorted({e.path for e in entries}))
    rules = {e.rule for e in entries}
    found = si.read_findings(done, len(rules))
    return {_key(target, d) for d in found}


def run_scanner(command: list[str], files: list[str]) -> subprocess.CompletedProcess:
    """Run the scanner, feeding it the file list on stdin."""
    # Dart reads stdin in the system code page (ANSI on Windows) but writes
    # UTF-8; sending UTF-8 there garbles non-ASCII names. A name the code page
    # cannot hold raises, which fails the check loudly.
    names = "\n".join(files).encode(locale.getencoding())
    done = subprocess.run(command, cwd=ROOT, input=names, capture_output=True, timeout=540)
    done.stdout = done.stdout.decode("utf-8", "replace")
    done.stderr = done.stderr.decode("utf-8", "replace")
    return done


def _key(target: Path, diagnostic: dict) -> tuple:
    """Make a finding comparable with an entry."""
    path = Path(diagnostic["filePath"]).resolve().relative_to(target)
    return path.as_posix(), diagnostic["ruleName"], diagnostic["line"]


def run_check() -> tuple[dict, int]:
    """Copy, strip, scan in every mode, and classify the entries."""
    with tempfile.TemporaryDirectory(prefix="stale_ignores_") as folder:
        target = Path(folder).resolve()
        # Refuse to write if the temp directory was configured inside the tree.
        if target.is_relative_to(ROOT):
            raise si.ScanError(f"temporary directory is inside the project: {target}")
        copy_support(target)
        entries, unchecked = make_copy(target)
        # Ids naming no installed rule cannot be enabled, so they are reported
        # on their own instead of being scanned.
        known, unknown = si.resolve_rules(entries, rule_catalog())
        findings = scan_modes(target, known) if known else set()
        return {**si.classify(known, findings), "unknown": unknown}, unchecked


def scan_modes(target: Path, entries: list[si.Entry]) -> set[tuple]:
    """Enable the named rules in the copy and union the findings of each mode."""
    rules = {e.rule for e in entries}
    (target / "analysis_options.yaml").write_text(si.build_config(rules), "utf-8")
    findings = set()
    for mode in MODES:
        findings |= scan(target, entries, mode)
    return findings


def report(result: dict, unchecked: int) -> None:
    """Print each questionable entry, then the totals."""
    for status in ("unknown", "stale", "uncertain"):
        for e in result[status]:
            print(f"{status}: {e.path}:{e.line} {e.rule}")
    counts = {status: len(found) for status, found in result.items()}
    total = sum(counts.values())
    print(
        f"saropa_lints ignore entries checked: {total}; live {counts['live']}, "
        f"stale {counts['stale']}, uncertain {counts['uncertain']}, "
        f"unknown rule {counts['unknown']}; "
        f"not checked (outside {', '.join(SCANNED)}): {unchecked}"
    )


def main() -> int:
    """Run the check and map the outcome to an exit code."""
    try:
        result, unchecked = run_check()
    except (si.ScanError, OSError, subprocess.SubprocessError, ValueError) as error:
        # Loud and distinct: a scan that did not run says nothing about staleness.
        print(f"STALE IGNORE CHECK FAILED: {error}", file=sys.stderr)
        return 2
    report(result, unchecked)
    return 1 if result["stale"] or result["unknown"] else 0


if __name__ == "__main__":
    sys.exit(main())
