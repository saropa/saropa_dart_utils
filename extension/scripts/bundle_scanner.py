#!/usr/bin/env python3
"""Compile the Dart scanner into extension/bin/<platform-arch>/ for the host platform.

WHY: CLI discovery (src/cli/cli-discovery.ts) looks for a bundled binary at
<extensionPath>/bin/<process.platform>-<process.arch>/saropa_scan[.exe]. Only the CI
release workflow used to populate that directory, so locally built .vsix files shipped
without a scanner and users had to set one up by hand. Running this from
`vscode:prepublish` makes every local package/release build self-contained.

Behavior:
  - Skips (fast) when the exe is newer than every scanner source file.
  - SAROPA_SKIP_SCANNER_BUNDLE=1 skips entirely (CI places prebuilt binaries itself).
  - A missing `dart` SDK is a loud warning, not a failure, so Dart-less CI jobs that build
    the universal .vsix keep working; a real compile error still fails the build.
"""
from __future__ import annotations

import os
import platform
import shutil
import subprocess
import sys
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCANNER = REPO / "tool" / "scanner"
BIN_ROOT = REPO / "extension" / "bin"


def platform_key() -> tuple[str, str]:
    """Return (<node platform>-<node arch>, exe name) matching cli-discovery.ts naming."""
    # Node's process.platform / process.arch vocabulary, NOT Python's, because the TS side
    # builds the directory name from those values.
    plat = {"Windows": "win32", "Darwin": "darwin", "Linux": "linux"}.get(platform.system())
    arch = {"AMD64": "x64", "x86_64": "x64", "arm64": "arm64", "aarch64": "arm64"}.get(platform.machine())
    if not plat or not arch:
        sys.exit(f"bundle_scanner: unsupported host {platform.system()}/{platform.machine()}")
    return f"{plat}-{arch}", "saropa_scan.exe" if plat == "win32" else "saropa_scan"


def newest_source_mtime() -> float:
    """Latest mtime among files that affect the compiled scanner."""
    # Only lib/, bin/ and the pubspec change the binary; tests, docs and the
    # (large) corpus must not force a recompile.
    files = [SCANNER / "pubspec.yaml", SCANNER / "pubspec.lock"]
    for sub in ("lib", "bin"):
        files += [p for p in (SCANNER / sub).rglob("*.dart")]
    return max((p.stat().st_mtime for p in files if p.is_file()), default=0.0)


def run(argv: list[str], cwd: Path) -> None:
    """Run a command, exiting with its code on failure (stdin closed: never prompts)."""
    rc = subprocess.run(argv, cwd=cwd, stdin=subprocess.DEVNULL).returncode
    if rc != 0:
        sys.exit(f"bundle_scanner: `{' '.join(argv)}` failed with exit {rc}")


def main() -> None:
    if os.environ.get("SAROPA_SKIP_SCANNER_BUNDLE") == "1":
        print("bundle_scanner: skipped (SAROPA_SKIP_SCANNER_BUNDLE=1)")
        return
    key, exe_name = platform_key()
    out = BIN_ROOT / key / exe_name
    # Freshness check first: avoids even needing the Dart SDK when the exe is current.
    if out.is_file() and out.stat().st_mtime >= newest_source_mtime():
        print(f"bundle_scanner: up to date ({out})")
        return
    dart = shutil.which("dart") or shutil.which("dart.bat")
    if not dart:
        # Warn, do not fail: see module docstring (Dart-less CI universal build).
        print("bundle_scanner: WARNING dart SDK not on PATH; scanner NOT bundled", file=sys.stderr)
        return
    out.parent.mkdir(parents=True, exist_ok=True)
    start = time.time()
    run([dart, "pub", "get"], SCANNER)
    run([dart, "compile", "exe", str(Path("bin") / "saropa_scan.dart"), "-o", str(out)], SCANNER)
    print(f"bundle_scanner: built {out} in {time.time() - start:.1f}s")


if __name__ == "__main__":
    main()
