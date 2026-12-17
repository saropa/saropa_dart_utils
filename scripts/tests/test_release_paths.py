"""Tests for the release manifest and workflow._release_paths (throwaway git repo, no network)."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

# The scripts import `modules.*` relative to scripts/, so mirror that here.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from modules import release_manifest, workflow  # noqa: E402

# Non-ASCII on purpose: git's default quoting octal-escapes these names.
UNICODE_NAME = "d\u00e9j\u00e0_vu_\u4e16\u754c.dart"


def git(cwd: Path, *args: str) -> None:
    """Run git quietly in the temp repo."""
    subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True)


class ReleasePathsTest(unittest.TestCase):
    """Only manifest-registered files (plus formatter .dart) may be returned."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.root = Path(self._tmp.name)
        # The manifest is module-level state; isolate every test from the last.
        release_manifest.clear()
        self.addCleanup(release_manifest.clear)
        git(self.root, "init", "-q")
        git(self.root, "config", "user.email", "t@example.com")
        git(self.root, "config", "user.name", "t")
        for name in ("pubspec.yaml", "CHANGELOG.md", "unrelated.txt", "lib.dart", UNICODE_NAME):
            (self.root / name).write_text("a\n", encoding="utf-8")
        git(self.root, "add", ".")
        git(self.root, "commit", "-q", "-m", "init")

    def write(self, name: str, text: str = "b\n") -> None:
        (self.root / name).write_text(text, encoding="utf-8")

    def test_empty_when_nothing_changed(self) -> None:
        release_manifest.register("pubspec.yaml", "CHANGELOG.md")
        self.assertEqual(workflow._release_paths(self.root), [])

    def test_empty_manifest_returns_nothing_even_with_changes(self) -> None:
        # An empty manifest must never fall back to "everything changed".
        self.write("unrelated.txt")
        self.assertEqual(workflow._release_paths(self.root), [])

    def test_only_registered_files_and_formatted_dart(self) -> None:
        release_manifest.register("pubspec.yaml", "CHANGELOG.md")
        self.write("pubspec.yaml")
        self.write("lib.dart")
        self.write("unrelated.txt")
        self.write("untracked.txt")
        self.assertEqual(
            sorted(workflow._release_paths(self.root)), ["lib.dart", "pubspec.yaml"]
        )

    def test_unregistered_file_is_not_staged(self) -> None:
        # CHANGELOG.md changed but no step registered it: it must stay out.
        release_manifest.register("pubspec.yaml")
        self.write("CHANGELOG.md")
        self.assertEqual(workflow._release_paths(self.root), [])

    def test_manifest_dedupes_and_normalizes_separators(self) -> None:
        release_manifest.register("extension\\package.json", "extension/package.json")
        self.assertEqual(release_manifest.registered(), ["extension/package.json"])

    def test_non_ascii_modified_dart_file(self) -> None:
        release_manifest.register("pubspec.yaml")
        self.write(UNICODE_NAME)
        self.assertEqual(workflow._release_paths(self.root), [UNICODE_NAME])

    def test_non_ascii_registered_untracked_file(self) -> None:
        name = "\u00fcber_\u6587\u4ef6.md"
        release_manifest.register(name)
        self.write(name)
        self.assertEqual(workflow._release_paths(self.root), [name])

    def test_staged_rename_returns_new_path_only(self) -> None:
        # The index already records the old path's deletion; adding it would
        # fail with "pathspec did not match".
        release_manifest.register("CHANGELOG.md", "CHANGELOG_HISTORY.md")
        git(self.root, "mv", "CHANGELOG.md", "CHANGELOG_HISTORY.md")
        self.assertEqual(workflow._release_paths(self.root), ["CHANGELOG_HISTORY.md"])

    def test_non_ascii_rename(self) -> None:
        new = "r\u00e9sum\u00e9_\u65b0.dart"
        release_manifest.register(UNICODE_NAME, new)
        git(self.root, "mv", UNICODE_NAME, new)
        self.assertEqual(workflow._release_paths(self.root), [new])

    def test_returned_paths_are_stageable(self) -> None:
        # End to end: whatever is returned must be accepted by `git add`.
        new = "r\u00e9sum\u00e9.dart"
        release_manifest.register(UNICODE_NAME, new, "pubspec.yaml")
        git(self.root, "mv", UNICODE_NAME, new)
        self.write("pubspec.yaml")
        paths = workflow._release_paths(self.root)
        git(self.root, "add", "--", *paths)
        git(self.root, "commit", "-q", "-m", "release")
        self.assertEqual(
            subprocess.run(["git", "status", "--porcelain"], cwd=self.root,
                           capture_output=True, text=True).stdout.strip(),
            "",
        )


if __name__ == "__main__":
    unittest.main()
