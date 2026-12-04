"""Recognize a flutter file collision worth one retry (used by test_runner)."""

from __future__ import annotations

import re

# Wordings that identify a collision on their own. The first is the English
# Windows OS message; the second is a dart:io class name, which no locale changes.
CLASH_TEXT = ("being used by another process", "PathAccessException")
# The two directories under build/ that concurrent flutter processes both write.
# Paths are never translated, and either separator (or a doubled one) can occur.
SHARED_DIR = re.compile(r"build[\\/]+(?:test_cache|unit_test_assets)\b")
# Locale-independent signs of "target exists or is in use": the dart:io class
# name, or the OS error number (Windows 183 and 32, POSIX EEXIST 17). The SDK
# sentence ("Cannot copy file to") and the OS message are deliberately ignored,
# because either can be reworded or translated.
CLASH_SIGN = re.compile(r"\bPathExistsException\b|\berrno\s*=\s*(?:17|32|183)\b")


def retry_reason(stalled: bool, raw: str, load_clash: bool) -> str | None:
    """Why a failed batch attempt is worth one retry; None if it is not."""
    # The stall comes first: after a kill, the output can hold clash text too.
    if stalled:
        return "stalled with no output, process tree killed"
    if load_clash:
        return "file collision while loading a test suite"
    if is_clash(raw):
        return "file collision in flutter output"
    return None


def is_clash(text: str) -> bool:
    """True if `text` from flutter itself reports a transient file collision."""
    if any(marker in text for marker in CLASH_TEXT):
        return True
    # Sign and shared path must share a line, so an unrelated "exists" error
    # printed near a harmless mention of build/ is not retried.
    return any(SHARED_DIR.search(line) and CLASH_SIGN.search(line)
               for line in text.splitlines())
