"""Tests for modules/version_sync.py and the release version resolution using it."""

import json
import sys
import tempfile
import unittest
from pathlib import Path

# The scripts import `modules.*` relative to scripts/, so mirror that here.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from modules import extension, release_flow, version_sync  # noqa: E402
from modules.release_report import StepError  # noqa: E402


def manifest(version: str) -> str:
    """package.json text with a nested "version" key that must stay untouched."""
    return ('{\n  "name": "x",\n  "contributes": { "version": "0.0.1" },\n'
            f'  "version": "{version}"\n}}\n')


def lock(version: str) -> str:
    """package-lock.json text with both root fields and one dependency."""
    return (f'{{\n  "name": "x",\n  "version": "{version}",\n  "packages": {{\n'
            f'    "": {{\n      "name": "x",\n      "version": "{version}"\n    }},\n'
            '    "node_modules/d": {\n      "version": "0.1.0"\n    }\n  }\n}\n')


class VersionSyncTest(unittest.TestCase):
    """Each test works on a throwaway project, never the real version files."""

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        (self.dir / "extension").mkdir()

    def write(self, name: str, text: str) -> None:
        """Write bytes so the test controls the line endings exactly."""
        (self.dir / name).write_bytes(text.encode("utf-8"))

    def read(self, name: str) -> str:
        """Read back without newline translation."""
        return (self.dir / name).read_bytes().decode("utf-8")

    def project(self, log: str, pubspec: str, ext: str, locked: str) -> None:
        """Create the four release files with the given versions."""
        self.write("CHANGELOG.md", f"# Changelog\n\n## [{log}]\n\nHi.\n")
        self.write("pubspec.yaml", f"name: x\r\nversion: {pubspec} # keep\r\n")
        self.write("extension/package.json", manifest(ext))
        self.write("extension/package-lock.json", lock(locked))

    def test_precedence_is_numeric_and_ranks_prereleases(self) -> None:
        key = version_sync.precedence
        self.assertLess(key("2.9.0"), key("2.10.0"))
        self.assertLess(key("2.2.0-rc.2"), key("2.2.0-rc.10"))
        self.assertLess(key("2.2.0-rc.10"), key("2.2.0"))
        self.assertEqual(key("2.2.0+7"), key("2.2.0"))

    def test_lagging_files_are_raised_and_formatting_kept(self) -> None:
        self.project("2.2.0", "2.1.9", "2.1.2", "2.1.0")
        self.assertEqual(release_flow.sync_release_version(self.dir), "2.2.0")
        self.assertEqual(self.read("pubspec.yaml"), "name: x\r\nversion: 2.2.0 # keep\r\n")
        self.assertEqual(self.read("extension/package.json"), manifest("2.2.0"))
        self.assertEqual(self.read("extension/package-lock.json"), lock("2.2.0"))
        self.assertIsNone(extension.check_version_lockstep(self.dir, "2.2.0"))

    def test_higher_file_wins_and_missing_entry_fails(self) -> None:
        self.project("2.2.0", "2.2.0", "2.10.0", "2.1.0")
        with self.assertRaisesRegex(StepError, "add a CHANGELOG.md entry for 2.10.0"):
            release_flow.sync_release_version(self.dir)
        self.assertIn("version: 2.10.0", self.read("pubspec.yaml"))
        self.assertEqual(self.read("extension/package.json"), manifest("2.10.0"))
        self.assertEqual(self.read("extension/package-lock.json"), lock("2.10.0"))

    def test_prerelease_highest_fails_without_writing(self) -> None:
        self.project("2.2.0", "2.3.0-dev", "2.1.2", "2.1.0")
        with self.assertRaisesRegex(StepError, "invalid release version"):
            release_flow.sync_release_version(self.dir)
        self.assertEqual(self.read("extension/package.json"), manifest("2.1.2"))

    def test_prerelease_below_release_is_replaced_whole(self) -> None:
        self.project("2.2.0", "2.2.0-dev", "2.2.0", "2.2.0")
        release_flow.sync_release_version(self.dir)
        self.assertIn("version: 2.2.0 # keep", self.read("pubspec.yaml"))

    def test_lockstep_reports_a_file_that_is_ahead(self) -> None:
        self.project("2.2.0", "2.2.0", "2.3.0", "2.2.0")
        self.assertIn("2.3.0", extension.check_version_lockstep(self.dir, "2.2.0"))

    def test_absent_lock_file_is_skipped(self) -> None:
        self.project("2.2.0", "2.2.0", "2.1.2", "2.1.0")
        (self.dir / "extension/package-lock.json").unlink()
        release_flow.sync_release_version(self.dir)
        self.assertEqual(json.loads(self.read("extension/package.json"))["version"], "2.2.0")

    def test_unreleased_bump_carries_every_version_file(self) -> None:
        self.project("2.2.0", "2.2.0", "2.2.0", "2.2.0")
        self.write("CHANGELOG.md", "## [Unreleased]\n\nNew.\n\n## [2.2.0]\n\nHi.\n")
        self.assertEqual(release_flow.resolve_version(self.dir, "patch"), "2.2.1")
        self.assertIn("version: 2.2.1", self.read("pubspec.yaml"))
        self.assertEqual(self.read("extension/package-lock.json"), lock("2.2.1"))


if __name__ == "__main__":
    unittest.main()
