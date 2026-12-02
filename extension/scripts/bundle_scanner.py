#!/usr/bin/env python3
"""Stage the Dart scanner for the extension: source copy always, host exe when possible.

WHY: CLI discovery (src/cli/cli-discovery.ts) looks for a bundled binary at
<extensionPath>/bin/<process.platform>-<process.arch>/saropa_scan[.exe], and the runtime
builds the scanner from <extensionPath>/scanner-src when no binary exists. Running this
from `vscode:prepublish` makes every package build self-contained.

Behavior:
  1. ALWAYS mirrors tool/scanner (pubspec, lib/, bin/) into extension/scanner-src,
     replacing stale content, even when the exe step is skipped or dart is missing.
  2. Exe step is skipped when SAROPA_SKIP_SCANNER_BUNDLE=1 (set on the CI vsce package
     steps, where prebuilt binaries are placed by release-scanner.yml or none are wanted).
  3. Staleness = content hash of the scanner sources + `dart --version` text, stored in
     a sidecar next to the exe. mtime is NOT used: it misses deleted files, checkouts
     that reset mtimes, and SDK upgrades.
  4. Builds from the working tree (not HEAD); warns when tool/scanner has uncommitted
     changes so a release is never silently built from unreviewed edits.
  5. Only the HOST exe can be compiled. A SAROPA_VSCE_TARGET (the vsce --target value)
     that differs from the host key means no host exe is written; the uncovered targets
     are printed. A missing dart SDK is a warning; a real compile error fails the build.
"""
from __future__ import annotations

import hashlib
import os
import platform
import shutil
import subprocess
import sys
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCANNER = REPO / "tool" / "scanner"
EXT = REPO / "extension"
BIN_ROOT = EXT / "bin"
SRC_DEST = EXT / "scanner-src"
# Every target release-scanner.yml builds; used only to report coverage gaps.
ALL_TARGETS = ["win32-x64", "linux-x64", "linux-arm64", "darwin-x64", "darwin-arm64"]
# Subtrees that affect the compiled scanner. assets/ is deliberately excluded: the AOT exe
# and a source build both fall back to the catalog embedded in lib/ (builtin_catalog.g.dart).
SRC_DIRS = ("lib", "bin")
SRC_FILES = ("pubspec.yaml", "pubspec.lock")


def platform_key() -> tuple[str, str]:
    """Return (<node platform>-<node arch>, exe name) matching cli-discovery.ts naming."""
    # Node's process.platform / process.arch vocabulary, NOT Python's, because the TS side
    # builds the directory name from those values.
    plat = {"Windows": "win32", "Darwin": "darwin", "Linux": "linux"}.get(platform.system())
    arch = {"AMD64": "x64", "x86_64": "x64", "arm64": "arm64", "aarch64": "arm64"}.get(platform.machine())
    if not plat or not arch:
        sys.exit(f"bundle_scanner: unsupported host {platform.system()}/{platform.machine()}")
    return f"{plat}-{arch}", "saropa_scan.exe" if plat == "win32" else "saropa_scan"


def source_files() -> list[Path]:
    """Sorted list of scanner files that feed the build (sorted for a stable hash)."""
    files = [SCANNER / n for n in SRC_FILES if (SCANNER / n).is_file()]
    for sub in SRC_DIRS:
        files += [p for p in (SCANNER / sub).rglob("*") if p.is_file()]
    return sorted(files)


def content_hash(dart_version: str) -> str:
    """Hash relative paths + bytes + SDK text so edits, deletions, renames and upgrades all change it."""
    h = hashlib.sha256(dart_version.encode())
    for p in source_files():
        h.update(p.relative_to(SCANNER).as_posix().encode() + b"\0")
        h.update(p.read_bytes() + b"\0")
    return h.hexdigest()


def copy_source() -> None:
    """Replace extension/scanner-src with the scanner sources (stale files must not survive)."""
    if SRC_DEST.exists():
        shutil.rmtree(SRC_DEST)
    files = source_files()
    for p in files:
        dest = SRC_DEST / p.relative_to(SCANNER)
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(p, dest)
    print(f"bundle_scanner: copied scanner source to {SRC_DEST} ({len(files)} files)")


def warn_if_dirty() -> None:
    """Warn (never fail) when the working tree differs from HEAD, since we build the tree."""
    try:
        out = subprocess.run(["git", "status", "--porcelain", "tool/scanner"], cwd=REPO,
                             capture_output=True, text=True).stdout.strip()
    except OSError:
        return
    if out:
        print("bundle_scanner: WARNING tool/scanner has uncommitted changes; "
              "building from the working tree, not HEAD", file=sys.stderr)


def dart_version(dart: str) -> str:
    """`dart --version` text (older SDKs print it to stderr, so merge both streams)."""
    r = subprocess.run([dart, "--version"], capture_output=True, text=True)
    return (r.stdout + r.stderr).strip()


def run(argv: list[str], cwd: Path) -> None:
    """Run a command, exiting with its code on failure (stdin closed: never prompts)."""
    rc = subprocess.run(argv, cwd=cwd, stdin=subprocess.DEVNULL).returncode
    if rc != 0:
        sys.exit(f"bundle_scanner: `{' '.join(argv)}` failed with exit {rc}")


def report_coverage(key: str, host_written: bool) -> None:
    """Print which vsce targets will have no bundled exe after this run."""
    have = {t for t in ALL_TARGETS if any((BIN_ROOT / t).glob("saropa_scan*"))}
    if host_written:
        have.add(key)
    missing = [t for t in ALL_TARGETS if t not in have]
    if missing:
        print(f"bundle_scanner: no bundled exe for targets: {', '.join(missing)}")


def build_exe() -> None:
    """Build the host exe unless the sidecar hash proves it is current."""
    key, exe_name = platform_key()
    target = os.environ.get("SAROPA_VSCE_TARGET", "").strip()
    if target and target != key:
        # A foreign-target package must not receive a host-built exe: it would not run there.
        print(f"bundle_scanner: vsce target {target} != host {key}; host exe not written")
        report_coverage(key, False)
        return
    dart = shutil.which("dart") or shutil.which("dart.bat")
    if not dart:
        # Warn, do not fail: Dart-less CI universal build must keep working.
        print("bundle_scanner: WARNING dart SDK not on PATH; scanner exe NOT bundled", file=sys.stderr)
        report_coverage(key, False)
        return
    out = BIN_ROOT / key / exe_name
    sidecar = out.with_name(exe_name + ".hash")
    digest = content_hash(dart_version(dart))
    if out.is_file() and sidecar.is_file() and sidecar.read_text().strip() == digest:
        print(f"bundle_scanner: up to date ({out})")
        report_coverage(key, True)
        return
    warn_if_dirty()
    out.parent.mkdir(parents=True, exist_ok=True)
    start = time.time()
    run([dart, "pub", "get"], SCANNER)
    run([dart, "compile", "exe", str(Path("bin") / "saropa_scan.dart"), "-o", str(out)], SCANNER)
    # Written only after a successful compile so a failed build is retried next time.
    sidecar.write_text(digest)
    print(f"bundle_scanner: built {out} in {time.time() - start:.1f}s")
    report_coverage(key, True)


def main() -> None:
    copy_source()
    if os.environ.get("SAROPA_SKIP_SCANNER_BUNDLE") == "1":
        print("bundle_scanner: exe step skipped (SAROPA_SKIP_SCANNER_BUNDLE=1)")
        return
    build_exe()


if __name__ == "__main__":
    main()
