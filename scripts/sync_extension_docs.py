#!/usr/bin/env python3
"""Copy the root README.md/CHANGELOG.md into extension/ (npm `sync-docs` entry point).

Thin wrapper so the extension's npm scripts (vscode:prepublish) reuse the single
implementation in scripts/modules/extension.py instead of carrying their own copy.
"""
import sys
from pathlib import Path

# Make `modules` importable when run directly from the extension/ npm hook.
sys.path.insert(0, str(Path(__file__).resolve().parent))

from modules import extension  # noqa: E402

if __name__ == "__main__":
    extension.sync_docs(Path(__file__).resolve().parent.parent)
