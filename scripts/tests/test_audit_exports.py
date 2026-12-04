"""Tests for the unexported-files report in modules/audit.py."""

import sys
import tempfile
import unittest
from pathlib import Path

# The scripts import `modules.*` relative to scripts/, so mirror that here.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from modules import audit  # noqa: E402

TITLE = "Lib files not exported from saropa_dart_utils.dart:"


class UnexportedFilesTest(unittest.TestCase):
    """Each test builds a throwaway project, never reading the real lib/."""

    def setUp(self) -> None:
        # A fresh directory per test, removed even when an assertion fails.
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.write("saropa_dart_utils.dart", "export 'graph/a.dart';\n")
        self.write("graph/a.dart")

    def write(self, rel: str, body: str = "") -> None:
        """Create a file under the throwaway lib/ directory."""
        path = self.root / "lib" / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(body, encoding="utf-8")

    def report(self) -> list[str]:
        """Return the report lines of the quality section."""
        return audit.audit_other_quality(self.root, self.root / "lib")

    def test_package_private_src_files_are_not_reported(self) -> None:
        """Leaving lib/src out of the barrel is intended."""
        self.write("src/graph/helper.dart")
        self.assertNotIn(TITLE, self.report())

    def test_public_unexported_files_are_still_reported(self) -> None:
        """Only the top-level src directory is exempt."""
        self.write("graph/b.dart")
        # A directory merely containing "src" in its name is still public.
        self.write("graph/src_utils.dart")
        lines = self.report()
        listed = lines[lines.index(TITLE) + 1 :]
        self.assertEqual(listed, ["  graph/b.dart", "  graph/src_utils.dart"])


if __name__ == "__main__":
    unittest.main()
