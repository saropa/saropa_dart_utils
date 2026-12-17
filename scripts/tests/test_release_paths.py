"""Tests for workflow._release_paths using a throwaway git repo (no network)."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

# The scripts import `modules.*` relative to scripts/, so mirror that here.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from modules import workflow  # noqa: E402


def git(cwd: Path, *args: str) -> None:
    """Run git quietly in the temp repo."""
    subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True)


class ReleasePathsTest(unittest.TestCase):
    """Only release-written files may be returned, never unrelated work."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.root = Path(self._tmp.name)
        git(self.root, "init", "-q")
        git(self.root, "config", "user.email", "t@example.com")
        git(self.root, "config", "user.name", "t")
        for name in ("pubspec.yaml", "CHANGELOG.md", "unrelated.txt", "lib.dart"):
            (self.root / name).write_text("a\n", encoding="utf-8")
        git(self.root, "add", ".")
        git(self.root, "commit", "-q", "-m", "init")

    def test_empty_when_nothing_changed(self) -> None:
        self.assertEqual(workflow._release_paths(self.root), [])

    def test_only_release_files_returned(self) -> None:
        (self.root / "pubspec.yaml").write_text("b\n", encoding="utf-8")
        (self.root / "lib.dart").write_text("b\n", encoding="utf-8")
        (self.root / "unrelated.txt").write_text("b\n", encoding="utf-8")
        (self.root / "untracked.txt").write_text("b\n", encoding="utf-8")
        self.assertEqual(
            sorted(workflow._release_paths(self.root)), ["lib.dart", "pubspec.yaml"]
        )


if __name__ == "__main__":
    unittest.main()
