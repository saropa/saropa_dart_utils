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


BOM = b"\xef\xbb\xbf"


class RawIoTest(unittest.TestCase):
    """CRLF and BOM must survive every CHANGELOG helper that writes."""

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.log = self.dir / "CHANGELOG.md"

    def test_update_unreleased_preserves_crlf(self) -> None:
        self.log.write_bytes(b"## [Unreleased]\r\nbody\r\n")
        vc.update_changelog_unreleased(self.log, "2.4.0")
        out = self.log.read_bytes()
        self.assertNotIn(b"\n", out.replace(b"\r\n", b""))
        self.assertTrue(out.endswith(b"\r\nbody\r\n"))
        self.assertIn(b"## [2.4.0] - ", out)

    def test_update_unreleased_preserves_lf_no_final_newline(self) -> None:
        self.log.write_bytes(b"## [Unreleased]\nbody")
        vc.update_changelog_unreleased(self.log, "2.4.0")
        out = self.log.read_bytes()
        self.assertNotIn(b"\r", out)
        self.assertTrue(out.endswith(b"\nbody"))

    def test_update_log_link_preserves_crlf(self) -> None:
        old = b"[log](" + vc.CHANGELOG_URL_BASE.encode() + b")"
        self.log.write_bytes(b"## [2.4.0] - 2026-01-01\r\nintro  " + old + b"\r\n")
        self.assertTrue(vc.update_log_link(self.log, "2.4.0"))
        out = self.log.read_bytes()
        self.assertIn(b"#v2-4-0)\r\n", out)
        self.assertNotIn(b"\n", out.replace(b"\r\n", b""))

    def test_retarget_preserves_crlf(self) -> None:
        link = vc.CHANGELOG_URL_BASE + "#v1-0-0"
        self.log.write_bytes(f"## [1.0.0]\r\n[log]({link})\r\n".encode())
        self.assertEqual(vc.retarget_old_major_links(self.dir, "2.0.0"), ["CHANGELOG.md"])
        out = self.log.read_bytes()
        self.assertIn(b"1.x/#v1-0-0)\r\n", out)
        self.assertNotIn(b"\n", out.replace(b"\r\n", b""))

    def test_readers_tolerate_crlf(self) -> None:
        self.log.write_bytes(b"## [2.4.0] - 2026-01-01\r\n\r\nHello intro\r\n\r\n### Added\r\n- x\r\n")
        self.assertEqual(vc.get_latest_changelog_version(self.log), "2.4.0")
        self.assertTrue(vc.has_release_intro(self.log, "2.4.0"))
        self.assertIn("Hello intro", vc.validate_changelog_version(self.dir, "2.4.0") or "")

    def test_strip_after_bom_and_bom_preserved(self) -> None:
        self.log.write_bytes(BOM + b"## [2.4.0] - WIP\r\nx\r\n")
        self.assertTrue(vc.strip_unreleased_suffix(self.log, VERSION))
        self.assertEqual(self.log.read_bytes(), BOM + b"## [2.4.0]\r\nx\r\n")

    def test_has_unreleased_and_update_after_bom(self) -> None:
        self.log.write_bytes(BOM + b"## [Unreleased]\nx\n")
        self.assertTrue(vc.has_unreleased_section(self.log))
        vc.update_changelog_unreleased(self.log, "2.4.0")
        out = self.log.read_bytes()
        self.assertTrue(out.startswith(BOM + b"## [2.4.0] - "))
        self.assertEqual(out.count(BOM), 1)

    def test_no_bom_not_added(self) -> None:
        self.log.write_bytes(b"## [2.4.0] - WIP\n")
        vc.strip_unreleased_suffix(self.log, VERSION)
        self.assertFalse(self.log.read_bytes().startswith(BOM))

    def test_ordering_strip_then_seal_leaves_clean_headers(self) -> None:
        """Both `[X] - Unreleased` and bare `[Unreleased]`: X is stripped, new gets date."""
        self.log.write_bytes(b"## [Unreleased]\nnew\n\n## [2.4.0] - Unreleased\nold\n")
        # Mirrors release_flow._resolve_unreleased's bump branch order.
        self.assertTrue(vc.strip_unreleased_suffix(self.log, "2.4.0"))
        vc.update_changelog_unreleased(self.log, "2.4.1")
        out = self.log.read_text(encoding="utf-8")
        self.assertIn("## [2.4.0]\nold", out)
        self.assertRegex(out, r"## \[2\.4\.1\] - \d{4}-\d{2}-\d{2}\nnew")
        self.assertNotIn("Unreleased", out)


class ResolveUnreleasedOrderingTest(unittest.TestCase):
    """release_flow._resolve_unreleased with version/manifest side effects mocked."""

    def test_bump_branch_strips_current_version_placeholder(self) -> None:
        from unittest import mock

        from modules import release_flow

        with tempfile.TemporaryDirectory() as tmp:
            log = Path(tmp) / "CHANGELOG.md"
            log.write_bytes(b"## [Unreleased]\nnew\n\n## [2.4.0] - Unreleased\nold\n")
            with mock.patch.object(release_flow.version_sync, "raise_versions"), \
                    mock.patch.object(release_flow, "_register_version_files"), \
                    mock.patch.object(release_flow.release_manifest, "register"):
                got = release_flow._resolve_unreleased(Path(tmp), "2.4.0", "patch")
            out = log.read_text(encoding="utf-8")
        self.assertEqual(got, "2.4.1")
        self.assertIn("## [2.4.0]\nold", out)
        self.assertNotIn("Unreleased", out)


if __name__ == "__main__":
    unittest.main()
