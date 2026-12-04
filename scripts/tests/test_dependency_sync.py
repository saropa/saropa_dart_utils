"""Tests for modules/dependency_sync.py: example sync and dependency notes."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

# The scripts import `modules.*` relative to scripts/, so mirror that here.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from modules import dependency_sync, release_flow  # noqa: E402
from modules.release_report import StepError  # noqa: E402


def pubspec(ui_spec: str, extra: str = "") -> str:
    """Root pubspec with a block dependency, a scalar one and a dev dependency."""
    return ("name: x\nversion: 1.1.0\n\ndependencies:\n  # why\n  flutter:\n    sdk: flutter\n"
            f"  material_ui: {ui_spec}\n  characters: ^1.4.0\n{extra}"
            "\ndev_dependencies:\n  fake_async: '>=1.3.0 <2.0.0'\n\nflutter:\n  x: ^9.0.0\n")


class DependencySyncTest(unittest.TestCase):
    """Each test works on a throwaway project, never the real pubspecs."""

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        (self.dir / "example").mkdir()

    def write(self, name: str, text: str) -> None:
        """Write bytes so the test controls the line endings exactly."""
        (self.dir / name).write_bytes(text.encode("utf-8"))

    def git(self, *args: str) -> None:
        """Run git in the throwaway project with a local identity and no hooks."""
        subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com",
                        "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false",
                        "-c", "core.hooksPath=none", *args],
                       cwd=self.dir, check=True, capture_output=True)

    def released(self, tag: str = "v1.0.0") -> None:
        """Commit a baseline pubspec and tag it as the previous release."""
        self.write("pubspec.yaml", pubspec("^1.11.0", "  gone: ^1.0.0\n"))
        self.git("init", "-q")
        self.git("add", "-A")
        self.git("commit", "-qm", "base")
        self.git("tag", tag)

    def changelog(self, body: str) -> None:
        """Release section for 1.1.0 above an older section naming everything."""
        self.write("CHANGELOG.md", f"## [1.1.0]\n\n{body}\n\n## [1.0.0]\n\n"
                                   "material_ui ^1.12.0 `gone`\n")

    def test_example_is_raised_and_formatting_kept(self) -> None:
        self.write("pubspec.yaml", pubspec("^1.12.0"))
        self.write("example/pubspec.yaml",
                   "dependencies:\r\n  material_ui: ^1.11.0 # keep\r\n"
                   "  characters: ^1.5.0\r\n  other: ^0.1.0\r\n"
                   "dev_dependencies:\r\n  fake_async: ^1.2.0\r\n")
        changed = dependency_sync.sync_example_constraints(self.dir)
        self.assertEqual(sorted(changed), ["fake_async", "material_ui"])
        self.assertEqual((self.dir / "example/pubspec.yaml").read_bytes().decode(),
                         "dependencies:\r\n  material_ui: ^1.12.0 # keep\r\n"
                         "  characters: ^1.5.0\r\n  other: ^0.1.0\r\n"
                         "dev_dependencies:\r\n  fake_async: '>=1.3.0 <2.0.0'\r\n")
        self.assertEqual(dependency_sync.sync_example_constraints(self.dir), [])

    def test_missing_example_and_unbounded_constraint_are_left_alone(self) -> None:
        self.write("pubspec.yaml", pubspec("^1.12.0"))
        self.assertEqual(dependency_sync.sync_example_constraints(self.dir), [])
        self.write("example/pubspec.yaml", "dependencies:\n  material_ui: any\n")
        self.assertEqual(dependency_sync.sync_example_constraints(self.dir), [])

    def test_unmentioned_change_and_removal_fail(self) -> None:
        self.released()
        self.write("pubspec.yaml", pubspec("^1.12.0"))
        # Name without the version, version inside a longer one, bare removed name.
        self.changelog("Uses material_ui. material_ui ^11.12.0. Now gone.")
        with self.assertRaisesRegex(StepError, "material_ui.*gone|gone.*material_ui"):
            release_flow.check_dependency_notes(self.dir, "1.1.0")

    def test_mentioned_changes_pass(self) -> None:
        self.released()
        self.write("pubspec.yaml", pubspec("^1.12.0"))
        self.changelog("- `material_ui` raised to `^1.12.0`.\n- Dropped `gone`.")
        release_flow.check_dependency_notes(self.dir, "1.1.0")

    def test_baseline_is_the_highest_lower_tag(self) -> None:
        self.released("v1.0.9")
        for tag in ("v1.0.10", "v1.1.0", "vnext"):
            self.git("tag", tag)
        self.assertEqual(dependency_sync.previous_release_tag(self.dir, "1.1.0"), "v1.0.10")
        self.assertIsNone(dependency_sync.previous_release_tag(self.dir, "1.0.0"))

    def test_git_failure_is_not_a_pass(self) -> None:
        # No repository: the check must raise rather than report nothing missing.
        self.write("pubspec.yaml", pubspec("^1.12.0"))
        (self.dir / ".git").write_text("gitdir: nowhere\n", encoding="utf-8")
        with self.assertRaises(RuntimeError):
            dependency_sync.unmentioned_changes(self.dir, "1.1.0")

    def test_new_steps_gate_the_release(self) -> None:
        for step in (release_flow.EXAMPLE, release_flow.DEP_NOTES):
            self.assertIn(step, release_flow.GATES)
            self.assertNotIn(step, release_flow.IGNORE_SAFE)


if __name__ == "__main__":
    unittest.main()
