"""Tests for the changelog link handling in modules/version_changelog.py."""

import sys
import tempfile
import unittest
from pathlib import Path

# The scripts import `modules.*` relative to scripts/, so mirror that here.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from modules import version_changelog as vc  # noqa: E402

BASE = vc.CHANGELOG_URL_BASE
GITHUB = "https://github.com/saropa/saropa_dart_utils/blob"
# The header line that sits above the first version heading in CHANGELOG.md.
HEADER = f"# Changelog\n\n> Full release history: <{BASE}>\n\n---\n\n"


class ChangelogLinkTest(unittest.TestCase):
    """Each test works on throwaway files, never the real changelogs."""

    def setUp(self) -> None:
        # A fresh directory per test, removed even when an assertion fails.
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.log = self.dir / "CHANGELOG.md"

    def write(self, body: str, name: str = "CHANGELOG.md") -> None:
        """Create a changelog file in the test directory."""
        # newline="\n" pins LF: the helpers now preserve line endings, so a
        # platform-default CRLF here would leak into the parsed note text.
        (self.dir / name).write_text(body, encoding="utf-8", newline="\n")

    def read(self, name: str = "CHANGELOG.md") -> str:
        """Read a changelog file back from the test directory."""
        return (self.dir / name).read_text(encoding="utf-8")

    def test_url_for_current_and_older_major(self) -> None:
        self.assertEqual(vc.changelog_url("9.8.3", 9), f"{BASE}#v9-8-3")
        self.assertEqual(vc.changelog_url("1.6.3", 2), f"{BASE}1.x/#v1-6-3")

    def test_url_for_build_suffix(self) -> None:
        self.assertEqual(
            vc.changelog_url("1.0.8+1", 2), f"{BASE}1.x/#v1-0-8-build-1"
        )
        self.assertEqual(vc.changelog_url("2.0.0+12", 2), f"{BASE}#v2-0-0-build-12")

    def test_pins_build_suffix_section(self) -> None:
        self.write(f"## [1.0.8+1]\n\nHi. [log]({GITHUB}/v1.0.8+1/CHANGELOG.md)\n")
        self.assertTrue(vc.update_log_link(self.log, "1.0.8+1"))
        self.assertIn(f"[log]({BASE}#v1-0-8-build-1)", self.read())

    def test_replaces_legacy_github_link(self) -> None:
        self.write(f"## [2.0.1]\n\nHi. [log]({GITHUB}/main/CHANGELOG.md)\n")
        self.assertTrue(vc.update_log_link(self.log, "2.0.1"))
        self.assertEqual(self.read(), f"## [2.0.1]\n\nHi. [log]({BASE}#v2-0-1)\n")

    def test_pins_unanchored_link_only_in_its_section(self) -> None:
        older = f"## [2.0.0]\n\nOld. [log]({BASE}#v2-0-0)\n"
        self.write(f"## [2.0.1]\n\nHi. [log]({BASE})\n\n{older}")
        self.assertTrue(vc.update_log_link(self.log, "2.0.1"))
        self.assertIn(f"Hi. [log]({BASE}#v2-0-1)", self.read())
        self.assertIn(older, self.read())

    def test_older_major_section_keeps_its_major_page(self) -> None:
        self.write(f"## [2.0.0]\n\nNew.\n\n## [1.6.3]\n\nOld. [log]({BASE})\n")
        self.assertTrue(vc.update_log_link(self.log, "1.6.3"))
        self.assertIn(f"[log]({BASE}1.x/#v1-6-3)", self.read())

    def test_missing_or_unrelated_link_is_not_touched(self) -> None:
        body = "## [2.0.1]\n\nHi. [log](https://example.com/x)\n"
        self.write(body)
        self.assertFalse(vc.update_log_link(self.log, "2.0.1"))
        self.assertEqual(self.read(), body)

    def test_new_major_retargets_both_files_once(self) -> None:
        self.write(
            f"{HEADER}## [3.0.0]\n\n[log]({BASE}#v3-0-0)\n\n"
            f"## [2.0.0]\n\n[log]({BASE}#v2-0-0)\n"
        )
        self.write(
            f"[log]({BASE}1.x/#v1-3-0) [log]({BASE}#v1-0-8-build-1)\n",
            "CHANGELOG_HISTORY.md",
        )
        changed = vc.retarget_old_major_links(self.dir, "3.0.0")
        self.assertEqual(changed, ["CHANGELOG.md", "CHANGELOG_HISTORY.md"])
        self.assertIn(f"[log]({BASE}#v3-0-0)", self.read())
        self.assertIn(f"[log]({BASE}2.x/#v2-0-0)", self.read())
        # The header link has no anchor and must stay on the base page.
        self.assertIn(f"<{BASE}>", self.read())
        self.assertEqual(
            self.read("CHANGELOG_HISTORY.md"),
            f"[log]({BASE}1.x/#v1-3-0) [log]({BASE}1.x/#v1-0-8-build-1)\n",
        )
        # A second sweep finds nothing left to move.
        self.assertEqual(vc.retarget_old_major_links(self.dir, "3.0.0"), [])

    def test_retarget_leaves_current_major_without_history_file(self) -> None:
        self.write(f"[log]({BASE}#v2-0-0)\n")
        self.assertEqual(vc.retarget_old_major_links(self.dir, "2.1.0"), [])

    def test_header_line_does_not_disturb_parsers(self) -> None:
        notes = f"Hi. [log]({BASE}#v2-0-0)\n\n### Added\n\n- x"
        self.write(f"{HEADER}## [2.0.0]\n\n{notes}\n\n## [1.6.3]\n\nOld.\n")
        self.assertEqual(vc.get_latest_changelog_version(self.log), "2.0.0")
        self.assertEqual(vc.validate_changelog_version(self.dir, "2.0.0"), notes)
        self.assertFalse(vc.has_unreleased_section(self.log))
        self.assertTrue(vc.has_release_intro(self.log, "2.0.0"))


if __name__ == "__main__":
    unittest.main()
