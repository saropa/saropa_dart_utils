"""Find a Chromium browser that can really run headless for the README cards.

Existence of the executable is not enough: an installed Edge can exit 0 while printing
nothing for --dump-dom, which used to abort the card run even though Chrome, installed
beside it, worked. So every candidate is probed and the first that answers wins.
"""

import os
import shutil
import subprocess
import sys
import tempfile
from collections.abc import Iterator
from pathlib import Path

# Command names to try on PATH, in order of preference.
NAMES = ("msedge", "chrome", "google-chrome", "chromium")
# Windows install locations below the program roots, same order of preference.
TAILS = (r"Microsoft\Edge\Application\msedge.exe", r"Google\Chrome\Application\chrome.exe")


def candidates() -> Iterator[str]:
    """Yield installed browsers: PATH first, then the standard install folders."""
    for name in NAMES:
        if found := shutil.which(name):
            yield found
    # Windows installers do not add browsers to PATH; ask the OS where programs live.
    roots = [os.environ.get(v) for v in ("ProgramFiles(x86)", "ProgramFiles", "LOCALAPPDATA")]
    for root in filter(None, roots):
        for tail in TAILS:
            if (path := Path(root) / tail).exists():
                yield str(path)


def can_dump_dom(browser: str, work: Path) -> bool:
    """Return True if the browser prints a DOM for a blank page in headless mode."""
    # A private profile stops an already running browser from swallowing the headless job.
    # ignore_cleanup_errors: Windows can hold profile files briefly after the browser exits.
    with tempfile.TemporaryDirectory(dir=work, ignore_cleanup_errors=True) as profile:
        args = [browser, "--headless=new", "--disable-gpu", "--no-first-run",
                f"--user-data-dir={profile}", "--dump-dom", "about:blank"]
        try:
            proc = subprocess.run(args, capture_output=True, timeout=60)
        except (OSError, subprocess.TimeoutExpired):
            # A browser that cannot start or hangs is simply unusable; try the next one.
            return False
    return b"<html" in proc.stdout


def find_browser(work: Path) -> str:
    """Return the first candidate that works headless; exit with the tried list if none."""
    tried = []
    for browser in candidates():
        if can_dump_dom(browser, work):
            return browser
        tried.append(browser)
    sys.exit("no working headless Edge/Chrome found; tried: " + (", ".join(tried) or "none"))
