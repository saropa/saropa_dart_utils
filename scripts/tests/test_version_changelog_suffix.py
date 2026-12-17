"""Tests for strip_unreleased_suffix placeholder handling in version_changelog."""

import sys
import tempfile
import unittest
from pathlib import Path

# The scripts import `modules.*` relative to scripts/, so mirror that here.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from modules import version_changelog as vc  # noqa: E402

VERSION = "2.4.0"
# Separator forms placed between the version and the placeholder word.
SEPARATORS = ["-", "\u2013", "\u2014", ":", "|"]


class StripSuffixTest(unittest.TestCase):
    """Each test uses a throwaway changelog, never the real one."""

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.log = Path(tmp.name) / "CHANGELOG.md"

    def run_strip(self, text: str) -> tuple[bool, str]:
        """Write `text`, strip for VERSION, return (changed, resulting text)."""
        self.log.write_text(text, encoding="utf-8")
        changed = vc.strip_unreleased_suffix(self.log, VERSION)
        return changed, self.log.read_text(encoding="utf-8")

    def test_every_word_with_every_separator(self) -> None:
        for word in vc.PLACEHOLDER_WORDS:
            for sep in SEPARATORS:
                for variant in (word, word.upper(), word.title()):
                    with self.subTest(word=variant, sep=sep):
                        changed, out = self.run_strip(f"## [2.4.0] {sep} {variant}\n\nbody\n")
                        self.assertTrue(changed)
                        self.assertEqual(out, "## [2.4.0]\n\nbody\n")

    def test_extra_whitespace(self) -> None:
        changed, out = self.run_strip("##  [2.4.0]   -    In   Progress   \nx\n")
        self.assertTrue(changed)
        self.assertEqual(out, "##  [2.4.0]\nx\n")

    def test_wrapped_forms(self) -> None:
        for wrapped in ("(Unreleased)", "[WIP]", "( draft )", "- (TBD)", "[Not Yet Released]"):
            with self.subTest(wrapped=wrapped):
                changed, out = self.run_strip(f"## [2.4.0] {wrapped}\nx\n")
                self.assertTrue(changed)
                self.assertEqual(out, "## [2.4.0]\nx\n")

    def test_unbracketed_version(self) -> None:
        changed, out = self.run_strip("## 2.4.0 - Pending\n")
        self.assertTrue(changed)
        self.assertEqual(out, "## 2.4.0\n")

    def test_trailing_real_date_kept(self) -> None:
        changed, out = self.run_strip("## [2.4.0] - Unreleased - 2026-12-16\n")
        self.assertTrue(changed)
        self.assertEqual(out, "## [2.4.0] - 2026-12-16\n")

    def test_real_date_untouched(self) -> None:
        text = "## [2.4.0] - 2026-12-16\n"
        changed, out = self.run_strip(text)
        self.assertFalse(changed)
        self.assertEqual(out, text)

    def test_other_versions_untouched(self) -> None:
        text = "## [2.3.0] - Unreleased\n## [2.4.1] - WIP\n## [2.4.10] - Draft\n"
        changed, out = self.run_strip(text)
        self.assertFalse(changed)
        self.assertEqual(out, text)

    def test_only_target_header_changes(self) -> None:
        changed, out = self.run_strip("## [2.4.0] - WIP\n## [2.3.0] - Unreleased\n")
        self.assertTrue(changed)
        self.assertEqual(out, "## [2.4.0]\n## [2.3.0] - Unreleased\n")

    def test_body_text_untouched(self) -> None:
        text = "## [2.4.0]\n\n- see [2.4.0] - Unreleased notes\n  ## [2.4.0] - WIP\n"
        changed, out = self.run_strip(text)
        self.assertFalse(changed)
        self.assertEqual(out, text)

    def test_bare_unreleased_header_untouched(self) -> None:
        text = "## [Unreleased]\n"
        changed, out = self.run_strip(text)
        self.assertFalse(changed)
        self.assertEqual(out, text)

    def test_longer_word_not_matched(self) -> None:
        text = "## [2.4.0] - Nextgen\n"
        changed, out = self.run_strip(text)
        self.assertFalse(changed)
        self.assertEqual(out, text)

    def run_raw(self, data: bytes) -> tuple[bool, bytes]:
        """Write raw bytes (exact newlines), strip, return (changed, bytes)."""
        self.log.write_bytes(data)
        changed = vc.strip_unreleased_suffix(self.log, VERSION)
        return changed, self.log.read_bytes()

    def test_crlf_preserved(self) -> None:
        changed, out = self.run_raw(b"## [2.4.0] - WIP  \r\nbody\r\n## [2.3.0]\r\n")
        self.assertTrue(changed)
        self.assertEqual(out, b"## [2.4.0]\r\nbody\r\n## [2.3.0]\r\n")

    def test_lf_preserved_and_no_trailing_newline(self) -> None:
        changed, out = self.run_raw(b"a\n## [2.4.0] - TBD")
        self.assertTrue(changed)
        self.assertEqual(out, b"a\n## [2.4.0]")

    def test_title_after_colon_or_pipe_untouched(self) -> None:
        for text in ("## [2.4.0] - Next: Plugin API\n", "## [2.4.0] - Draft | notes\n"):
            with self.subTest(text=text):
                changed, out = self.run_strip(text)
                self.assertFalse(changed)
                self.assertEqual(out, text)

    def test_idempotent(self) -> None:
        self.assertTrue(self.run_strip("## [2.4.0] - Unreleased\n")[0])
        self.assertFalse(vc.strip_unreleased_suffix(self.log, VERSION))


if __name__ == "__main__":
    unittest.main()
