#!/usr/bin/env python3
"""Copy the repo-root README.md and CHANGELOG.md into extension/, optionally then run vsce.

Why this exists
---------------
The extension keeps NO README or CHANGELOG of its own. The single source of truth is the repo
root (README.md has a "VS Code extension" section; CHANGELOG.md has "Extension:" entries). But
vsce only reads README.md / CHANGELOG.md from the extension folder, so without a copy the
Marketplace / Open VSX pages would be empty. The copies are gitignored (extension/.gitignore)
so they can never be committed or drift from the root.

Why copy and not symlink: symlinks are unreliable on Windows (need privileges / dev mode).

Usage (run from anywhere):
    python scripts/publish.py sync                   # copy only (used by the npm vscode:prepublish hook)
    python scripts/publish.py package [vsce args]    # copy, then `vsce package [args]`
    python scripts/publish.py publish [vsce args]    # copy, then `vsce publish [args]`

scripts/ is excluded from the VSIX by .vscodeignore, so this file is never shipped.
"""
from __future__ import annotations

import re
import shutil
import subprocess
import sys
from pathlib import Path

# extension/ is the parent of scripts/; the repo root is one level above that.
EXT_DIR = Path(__file__).resolve().parent.parent
ROOT_DIR = EXT_DIR.parent
DOCS = ("README.md", "CHANGELOG.md")

# Relative links and images in the root docs resolve against the repo root, not extension/, so a
# packaged copy would point at nothing. They are rewritten to absolute GitHub URLs (images use the
# raw host so they render on the Marketplace page).
BLOB = "https://github.com/saropa/saropa_dart_utils/blob/main/"
RAW = "https://raw.githubusercontent.com/saropa/saropa_dart_utils/main/"
# Matches `](target)` / `![alt](target)` where target is not already absolute, an anchor or mailto.
LINK = re.compile(r"(!?)\]\((?!https?:|#|mailto:)([^)\s]+)\)")


def absolutize(text: str) -> str:
    """Rewrite repo-root-relative markdown links/images to absolute GitHub URLs."""

    def repl(m: re.Match) -> str:
        bang, target = m.group(1), m.group(2)
        clean = re.sub(r"^\.?/", "", target)
        return f"{bang}]({(RAW if bang else BLOB)}{clean})"

    return LINK.sub(repl, text)


def sync_docs() -> None:
    """Copy the root docs into extension/ (overwriting any previous copy)."""
    for name in DOCS:
        src = ROOT_DIR / name
        if not src.is_file():
            # Fail loudly: shipping without the docs would silently publish an empty listing.
            raise SystemExit(f"publish.py: missing {src}")
        text = src.read_text(encoding="utf-8")
        (EXT_DIR / name).write_text(absolutize(text), encoding="utf-8", newline="")
        print(f"publish.py: copied {name} from repo root")


def run_vsce(verb: str, extra: list[str]) -> int:
    """Run `vsce <verb>` in extension/. vscode:prepublish re-runs the sync, which is harmless."""
    npx = shutil.which("npx") or shutil.which("npx.cmd")
    if not npx:
        raise SystemExit("publish.py: npx not found on PATH")
    return subprocess.call([npx, "vsce", verb, *extra], cwd=EXT_DIR)


def main(argv: list[str]) -> int:
    mode = argv[0] if argv else "sync"
    if mode not in ("sync", "package", "publish"):
        print(__doc__)
        return 2
    sync_docs()
    if mode == "sync":
        return 0
    return run_vsce(mode, argv[1:])


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
