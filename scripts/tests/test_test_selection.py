"""Tests for the source-to-test mapping in modules/test_selection.py."""

import sys
import tempfile
import unittest
from pathlib import Path

# The scripts import `modules.*` relative to scripts/, so mirror that here.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from modules import test_selection  # noqa: E402

IMPORT = "import 'package:x/graph/tree.dart';\n"


class MapLibToTestsTest(unittest.TestCase):
    """Each test builds a throwaway project, never reading the real one."""

    def setUp(self) -> None:
        # A fresh directory per test, removed even when an assertion fails.
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def write(self, rel: str, body: str = IMPORT) -> None:
        """Create a file in the throwaway project."""
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(body, encoding="utf-8")

    def mapped(self) -> list[str]:
        """Map the one source file used by these tests."""
        return test_selection.map_lib_to_tests(self.root, "lib/graph/tree.dart")

    def test_split_parts_are_selected_with_the_mirrored_test(self) -> None:
        """A split part is selected after the mirrored test."""
        self.write("test/graph/tree_test.dart")
        self.write("test/graph/tree_flatten_test.dart")
        self.assertEqual(
            self.mapped(),
            ["test/graph/tree_test.dart", "test/graph/tree_flatten_test.dart"],
        )

    def test_unrelated_neighbors_are_not_selected(self) -> None:
        """Sharing a prefix, a folder or the import alone is not enough."""
        self.write("test/graph/tree_test.dart")
        # Shares the prefix but tests another source.
        self.write("test/graph/tree_map_test.dart", "import 'package:x/graph/tree_map.dart';\n")
        # Imports the source but is neither the mirrored test nor a part of it.
        self.write("test/graph/other_test.dart")
        self.write("test/other/tree_part_test.dart")
        self.assertEqual(self.mapped(), ["test/graph/tree_test.dart"])

    def test_without_a_mirrored_test_every_importer_is_selected(self) -> None:
        """With nothing to mirror, the importing tests stand in."""
        self.write("test/graph/other_test.dart")
        self.assertEqual(self.mapped(), ["test/graph/other_test.dart"])

    def test_a_longer_folder_name_is_not_a_match(self) -> None:
        """graph/tree.dart must not be found inside subgraph/tree.dart."""
        self.write("test/graph/other_test.dart", "import 'package:x/subgraph/tree.dart';\n")
        # A relative import has the opening quote right before the path.
        self.write("test/graph/quoted_test.dart", "import 'graph/tree.dart';\n")
        self.assertEqual(self.mapped(), ["test/graph/quoted_test.dart"])


if __name__ == "__main__":
    unittest.main()
