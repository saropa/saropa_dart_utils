"""Guards what the test runner assumes about the installed Flutter tool.

Reads the local flutter_tools source; no flutter command is run. Skipped when
no Flutter checkout is found. A failure means the installed Flutter changed
how it names or writes shared build files: recheck SLOT_DEFINE (test_runner)
and modules/asset_prime.py before trusting parallel runs.
"""

import os
import re
import shutil
import unittest
from pathlib import Path


def _tool_source() -> Path | None:
    """flutter_tools/lib/src of FLUTTER_ROOT or the `flutter` on PATH, if any."""
    root = os.environ.get("FLUTTER_ROOT")
    if not root:
        launcher = shutil.which("flutter")
        if not launcher:
            return None
        root = Path(launcher).resolve().parents[1]  # <root>/bin/flutter
    source = Path(root) / "packages" / "flutter_tools" / "lib" / "src"
    return source if source.is_dir() else None


def _function(source: str, name: str) -> str:
    """Text from the declaration of `name` to the next closing brace at its indent."""
    match = re.search(rf"^( *)[^\n=.]*\b{name}\(.*?^\1\}}$", source, re.M | re.S)
    return match.group(0) if match else ""


SOURCE = _tool_source()


@unittest.skipIf(SOURCE is None, "no local Flutter tool source")
class FlutterAssumptionTest(unittest.TestCase):
    """Facts about flutter_tools that the parallel runner depends on."""

    def _read(self, relative: str) -> str:
        """Read one tool file; a moved file is itself a changed assumption."""
        path = SOURCE / relative
        self.assertTrue(path.is_file(), f"flutter_tools file moved: {path}")
        return path.read_text(encoding="utf-8")

    def test_dart_defines_are_hashed_into_the_kernel_cache_name(self) -> None:
        """Per-slot defines give per-slot cache files only while this holds."""
        body = _function(self._read("bundle.dart"), "getDefaultCachedKernelPath")
        for needed in ("buffer.writeAll(dartDefines)", "md5.convert",
                       "${buildPrefix}cache.dill"):
            self.assertIn(needed, body)

    def test_the_test_compiler_passes_its_defines_to_that_name(self) -> None:
        """`flutter test` must feed the build's defines into the cache path."""
        body = _function(self._read("test/test_compiler.dart"), "_computeTestFilePath")
        for needed in ("'test_cache'", "getDefaultCachedKernelPath(",
                       "dartDefines: buildInfo.dartDefines"):
            self.assertIn(needed, body)

    def test_current_assets_are_not_rewritten(self) -> None:
        """Priming works only while a current bundle is left untouched."""
        source = self._read("commands/test.dart")
        self.assertRegex(source, r"if \(_needsRebuild\([^)]*\)\) \{\s*await writeBundle\(")


if __name__ == "__main__":
    unittest.main()
