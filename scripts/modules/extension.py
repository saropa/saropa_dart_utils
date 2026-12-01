"""Saropa Utils VS Code extension release steps, driven from scripts/publish.py.

The extension (extension/) shares the Dart package's version and keeps NO README or
CHANGELOG of its own: the repo-root files are the single source of truth. vsce only
reads those files from the extension folder, so they are copied in (gitignored) with
relative links rewritten to absolute GitHub URLs. This module is the ONE place that
logic lives; `npm run sync-docs` reaches it through scripts/sync_extension_docs.py.
"""

import json
import re
import shutil
import subprocess
from pathlib import Path

# Root docs mirrored into extension/ before packaging.
DOCS = ("README.md", "CHANGELOG.md")

# Relative links/images in the root docs resolve against the repo root, so a copy
# inside extension/ would point at nothing. Rewrite to absolute GitHub URLs (images use
# the raw host so they render on the Marketplace page).
BLOB = "https://github.com/saropa/saropa_dart_utils/blob/main/"
RAW = "https://raw.githubusercontent.com/saropa/saropa_dart_utils/main/"
# Matches `](target)` / `![alt](target)` where target is not absolute, an anchor or mailto.
LINK = re.compile(r"(!?)\]\((?!https?:|#|mailto:)([^)\s]+)\)")


def absolutize(text: str) -> str:
    """Rewrite repo-root-relative markdown links/images to absolute GitHub URLs."""

    def repl(m: re.Match) -> str:
        bang, target = m.group(1), m.group(2)
        clean = re.sub(r"^\.?/", "", target)
        return f"{bang}]({(RAW if bang else BLOB)}{clean})"

    return LINK.sub(repl, text)


def sync_docs(project_dir: Path) -> None:
    """Copy the root docs into extension/ (overwriting any previous copy).

    Raises SystemExit when a source doc is missing: shipping without the docs would
    silently publish an empty Marketplace listing.
    """
    ext_dir = project_dir / "extension"
    for name in DOCS:
        src = project_dir / name
        if not src.is_file():
            raise SystemExit(f"sync-docs: missing {src}")
        text = src.read_text(encoding="utf-8")
        # newline="" keeps the LF endings produced by absolutize untouched on Windows.
        (ext_dir / name).write_text(absolutize(text), encoding="utf-8", newline="")
        print(f"sync-docs: copied {name} from repo root")


def extension_version(project_dir: Path) -> str:
    """Read the version field of extension/package.json."""
    pkg = json.loads((project_dir / "extension" / "package.json").read_text(encoding="utf-8"))
    return str(pkg.get("version", ""))


def check_version_lockstep(project_dir: Path, version: str) -> str | None:
    """Return an error message when the extension version differs from `version`, else None.

    Run BEFORE the irreversible pub.dev publish so a drift is caught while nothing
    has shipped yet, instead of leaving the package and extension out of step.
    """
    ext = extension_version(project_dir)
    if ext != version:
        return (
            f"extension/package.json version '{ext}' != pubspec version '{version}'. "
            "Keep them in lockstep (edit extension/package.json) before releasing."
        )
    return None


def _npx() -> str | None:
    """Locate npx (npx.cmd on Windows); None when Node is not installed."""
    return shutil.which("npx") or shutil.which("npx.cmd")


def vsce_argv() -> list[str] | None:
    """Command line for `npx vsce publish`, or None when npx is missing.

    Single source for the command so the blocking and background runners cannot
    drift apart. vscode:prepublish re-runs sync-docs and the production build, so
    no separate build step is needed.
    """
    npx = _npx()
    return [npx, "vsce", "publish"] if npx else None


def run_vsce_publish(project_dir: Path) -> int:
    """Run `npx vsce publish` in extension/ and return its exit code.

    Returns -1 when npx is missing (nothing was run).
    """
    argv = vsce_argv()
    if not argv:
        return -1
    return subprocess.call(argv, cwd=project_dir / "extension")
