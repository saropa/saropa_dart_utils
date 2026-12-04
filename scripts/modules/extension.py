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

from . import version_sync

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


# vsce (`vsce package`) rejects ANY svg image in the packaged README/CHANGELOG
# except from its trusted badge hosts ("SVGs are restricted in README.md"). The
# root docs keep their SVG badges for GitHub/pub.dev, so the EXTENSION COPY is
# rewritten instead. shields.io is on vsce's trusted list; everything else
# (e.g. raw.githubusercontent.com coverage badge) is not.
TRUSTED_SVG_HOSTS = ("img.shields.io", "badgen.net", "api.travis-ci.com", "travis-ci.com")
MD_IMG = re.compile(r"!\[([^\]]*)\]\(\s*([^)\s]+)[^)]*\)")
HTML_IMG = re.compile(r"<img[^>]*>", re.IGNORECASE)


def _is_bad_svg(url: str) -> bool:
    """True for an .svg URL (query/fragment ignored) not on a trusted badge host."""
    path = re.split(r"[?#]", url, maxsplit=1)[0].lower()
    return path.endswith(".svg") and not any(
        f"//{host}/" in url for host in TRUSTED_SVG_HOSTS)


def strip_untrusted_svgs(text: str, doc: str = "") -> str:
    """Replace untrusted-host SVG images by their alt text and print each change.

    No PNG equivalents exist in assets/badges/, so the image is dropped and its alt
    text kept as plain text. For a linked badge `[![alt](img.svg)](link)` the
    result is `[alt](link)`: the link survives as a text link. Covers markdown
    `![..](..)` and HTML `<img src=..>`.
    """

    def md(m: re.Match) -> str:
        if not _is_bad_svg(m.group(2)):
            return m.group(0)
        print(f"sync-docs: {doc}: dropped svg image {m.group(2)} (kept alt '{m.group(1)}')")
        return m.group(1)

    def html(m: re.Match) -> str:
        src = re.search(r"src\s*=\s*[\"']([^\"']+)[\"']", m.group(0), re.IGNORECASE)
        if not src or not _is_bad_svg(src.group(1)):
            return m.group(0)
        alt = re.search(r"alt\s*=\s*[\"']([^\"']*)[\"']", m.group(0), re.IGNORECASE)
        print(f"sync-docs: {doc}: dropped svg <img> {src.group(1)}")
        return alt.group(1) if alt else ""

    return HTML_IMG.sub(html, MD_IMG.sub(md, text))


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
        (ext_dir / name).write_text(strip_untrusted_svgs(absolutize(text), name), encoding="utf-8", newline="")
        print(f"sync-docs: copied {name} from repo root")


def check_version_lockstep(project_dir: Path, version: str) -> str | None:
    """Return an error message when any version file differs from `version`, else None.

    Run BEFORE the irreversible pub.dev publish so a drift is caught while nothing
    has shipped yet, instead of leaving the package and extension out of step.
    Lagging files have already been raised by the caller, so a mismatch means a
    file is ahead of the release; it is reported, never lowered.
    """
    wanted = version_sync.precedence(version)
    wrong = [f"{f.name} {f.label} '{f.value}'" for f in version_sync.read_fields(project_dir)
             if version_sync.precedence(f.value) != wanted]
    if wrong:
        return (
            f"{', '.join(wrong)} != release version '{version}'. "
            "Add a CHANGELOG.md entry for the higher version and re-run."
        )
    return None


def _npx() -> str | None:
    """Locate npx (npx.cmd on Windows); None when Node is not installed."""
    return shutil.which("npx") or shutil.which("npx.cmd")


def extension_name(project_dir: Path) -> str:
    """Read the `name` field of extension/package.json (vsce's file-name stem)."""
    pkg = json.loads((project_dir / "extension" / "package.json").read_text(encoding="utf-8"))
    return str(pkg.get("name", ""))


def vsix_path(project_dir: Path, version: str) -> Path:
    """THE single, stable location of the release .vsix (absolute).

    The .vsix lives in the PROJECT ROOT (`<root>/<name>-<version>.vsix`, gitignored
    via `*.vsix`), not in extension/: the release artifact must be easy to find and
    must not sit inside the extension source tree that vsce packages. `vsce package
    --out` takes an absolute path, so running vsce from extension/ still writes it
    here. Every consumer (build, publish, summary) derives the path HERE so the
    file that is built is provably the file that is published.
    """
    return (project_dir / f"{extension_name(project_dir)}-{version}.vsix").resolve()


def vsce_package_argv(out: Path) -> list[str] | None:
    """`npx vsce package --out <out>`, or None when npx is missing.

    vscode:prepublish (sync-docs + production build) runs as part of packaging, so
    no separate build step is needed.
    """
    npx = _npx()
    return [npx, "vsce", "package", "--out", str(out)] if npx else None


def vsce_publish_argv(vsix: Path) -> list[str] | None:
    """`npx vsce publish --packagePath <vsix>`, or None when npx is missing.

    WHY --packagePath: publishes EXACTLY the file the release already built (and
    printed), instead of letting vsce silently rebuild a different one.
    """
    npx = _npx()
    return [npx, "vsce", "publish", "--packagePath", str(vsix)] if npx else None


def build_vsix(project_dir: Path, version: str) -> tuple[bool, str]:
    """Build the .vsix at `vsix_path`; return (ok, message). Never prompts.

    The stale file is deleted first so a failed build can never leave an old
    package that a later publish would ship. stdin is DEVNULL so a vsce question
    (e.g. missing repository field) fails fast instead of waiting for a human.
    """
    out = vsix_path(project_dir, version)
    argv = vsce_package_argv(out)
    if not argv:
        return False, "npx not found on PATH; install Node.js"
    out.unlink(missing_ok=True)
    proc = subprocess.run(argv, cwd=project_dir / "extension", stdin=subprocess.DEVNULL)
    if proc.returncode != 0:
        return False, f"vsce package exit {proc.returncode}"
    if not out.is_file() or out.stat().st_size == 0:
        return False, f"vsce reported success but {out} is missing or empty"
    return True, str(out)
