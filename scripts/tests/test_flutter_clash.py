"""Tests for modules/flutter_clash.py."""

import sys
import unittest
from pathlib import Path

# The scripts import `modules.*` relative to scripts/, so mirror that here.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from modules.flutter_clash import is_clash, retry_reason  # noqa: E402


class RetryReasonTest(unittest.TestCase):
    """The reason shown on a RETRY line names the actual trigger."""

    def test_each_trigger_has_its_own_reason(self) -> None:
        """Stall, load collision and output collision are told apart."""
        self.assertIn("stalled", retry_reason(True, "", False))
        self.assertIn("loading", retry_reason(False, "", True))
        self.assertIn("output", retry_reason(False, "PathAccessException", False))
        self.assertIsNone(retry_reason(False, "compiler exploded", False))


class IsClashTest(unittest.TestCase):
    """Collisions are found without depending on SDK or OS sentences."""

    def test_wording_and_locale_variants_are_collisions(self) -> None:
        """Class name or error number plus a shared build path is enough."""
        for text in (
            r"PathExistsException: Cannot copy file to 'D:\p\build\test_cache\a.dill'",
            "PathExistsException: reworded, path = '/p/build/test_cache/a.dill'",
            r"FileSystemException: x, path = 'D:\\p\\build\\unit_test_assets\\f' (errno = 32)",
            "Erreur: 'build/test_cache/a.dill' (OS Error: Le fichier existe, errno = 17)",
            "PathAccessException: Cannot open file",
        ):
            with self.subTest(text=text):
                self.assertTrue(is_clash(text))

    def test_ordinary_errors_are_not_collisions(self) -> None:
        """An error outside the shared directories, or of another kind, stays."""
        for text in (
            "PathExistsException: Cannot create file, path = '/tmp/x' (errno = 183)",
            "PathNotFoundException: path = 'build/test_cache/a.dill' (errno = 2)",
            "Compiling build/test_cache/a.dill\nPathExistsException: other",
            "'build/test_cache/a.dill' (errno = 1830)",
            "Expected: <1> Actual: <2>",
        ):
            with self.subTest(text=text):
                self.assertFalse(is_clash(text))


if __name__ == "__main__":
    unittest.main()
