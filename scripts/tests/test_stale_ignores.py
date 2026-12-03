"""Tests for check_stale_ignores.py and its parsing and matching modules."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

# The scripts import `modules.*` relative to scripts/, so mirror that here.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import check_stale_ignores as check  # noqa: E402
from modules import stale_ignores as si  # noqa: E402

# Built by concatenation so no scanner reads these fixtures as real comments.
IG = "// ig" + "nore: "
IGF = "// ig" + "nore_for_file: "


def strip(content: str) -> tuple[str, list[si.Entry]]:
    """Strip a fixture file with a fixed name."""
    return si.strip_file("lib/a.dart", content)


class ParseTest(unittest.TestCase):
    """Reading id lists out of directive text."""

    def test_reason_is_not_part_of_the_list(self) -> None:
        ids, rest = si.parse_ids("saropa_lints/a, b -- why, c")
        self.assertEqual(ids, ["saropa_lints/a", "b"])
        self.assertEqual(rest, " -- why, c")

    def test_non_id_shapes_yield_nothing(self) -> None:
        self.assertEqual(si.parse_ids("type=lint")[0], [])

    def test_doc_comments_strings_and_block_comments_are_skipped(self) -> None:
        for source in (
            f"/// {IG}saropa_lints/a",
            f"final s = '{IG}saropa_lints/a';",
            f"/* /* */\n{IG}saropa_lints/a\n*/",
        ):
            with self.subTest(source=source):
                self.assertEqual(strip(source), (source, []))

    def test_odd_quote_before_trailing_ignore_is_still_found(self) -> None:
        for code in ('f("it\'s");', "f('say \"');", "f('a\\'b');", "f(r'c:\\');", "f('${m['k']}');"):
            with self.subTest(code=code):
                out, entries = strip(f"{code} {IG}saropa_lints/a\n")
                self.assertEqual((out, len(entries)), (f"{code} //\n", 1))

    def test_text_inside_triple_quoted_strings_is_left_alone(self) -> None:
        for quote in ("'''", '"""', 'r"""'):
            end = quote.lstrip("r")
            body = f"final s = {quote}\nit's\n{IG}saropa_lints/a\n{end};\n"
            with self.subTest(quote=quote):
                out, entries = strip(f"{body}{IG}saropa_lints/b\nx();\n")
                self.assertEqual(out, f"{body}//\nx();\n")
                self.assertEqual([e.rule for e in entries], ["b"])


class StripTest(unittest.TestCase):
    """Removing saropa_lints ids from file content."""

    def test_sole_rule_with_reason_leaves_empty_comment(self) -> None:
        out, entries = strip(f"  {IG}saropa_lints/a -- why\n  x();\n")
        self.assertEqual(out, "  //\n  x();\n")
        self.assertEqual([(e.rule, e.line) for e in entries], [("a", 1)])

    def test_multi_rule_line_keeps_other_ids_and_reason(self) -> None:
        out, entries = strip(f"{IG}saropa_lints/a, unused_result, saropa_lints/b -- why\n")
        self.assertEqual(out, f"{IG}unused_result -- why\n")
        self.assertEqual([e.rule for e in entries], ["a", "b"])

    def test_unprefixed_ids_are_untouched(self) -> None:
        source = f"{IG}unused_result -- why\r\n"
        self.assertEqual(strip(source), (source, []))

    def test_inline_comment_covers_its_own_line_and_keeps_crlf(self) -> None:
        out, entries = strip(f"x(); {IG}saropa_lints/a\r\ny();\r\n")
        self.assertEqual(out, "x(); //\r\ny();\r\n")
        self.assertEqual(entries[0].covers, {1})

    def test_standalone_reaches_past_comments_and_annotations(self) -> None:
        _, entries = strip(f"{IG}saropa_lints/a\n// note\n@override\nx();\ny();\n")
        self.assertEqual(entries[0].covers, {2, 3, 4})

    def test_file_wide_covers_everything(self) -> None:
        _, entries = strip(f"{IGF}saropa_lints/a-b\n")
        self.assertEqual((entries[0].rule, entries[0].covers), ("a-b", None))


class ResolveTest(unittest.TestCase):
    """Mapping written ids onto the installed rules."""

    CATALOG = {"rules": ["a_b"], "aliases": {"old": "a_b"}}

    def test_aliases_and_hyphens_resolve_and_the_rest_is_unknown(self) -> None:
        ids = ("a_b", "a-b", "old", "gone", "ol-d")
        line = IG + ", ".join(f"saropa_lints/{i}" for i in ids)
        known, unknown = si.resolve_rules(strip(line)[1], self.CATALOG)
        self.assertEqual([e.rule for e in known], ["a_b"] * 3)
        self.assertEqual([e.rule for e in unknown], ["gone", "ol-d"])


class ClassifyTest(unittest.TestCase):
    """Matching findings from the stripped copy back to entries."""

    def statuses(self, content: str, findings: list[tuple]) -> dict[str, list]:
        """Classify a fixture; findings are (rule, line) pairs."""
        found = {("lib/a.dart", rule, line) for rule, line in findings}
        result = si.classify(strip(content)[1], found)
        return {k: [e.rule for e in v] for k, v in result.items()}

    def test_finding_on_covered_line_is_live(self) -> None:
        result = self.statuses(f"{IG}saropa_lints/a, saropa_lints/b\nx();\n", [("a", 2)])
        self.assertEqual(result, {"live": ["a"], "stale": ["b"], "uncertain": []})

    def test_unexplained_finding_elsewhere_is_uncertain(self) -> None:
        result = self.statuses(f"{IG}saropa_lints/a\nx(\n  y);\n", [("a", 3)])
        self.assertEqual(result["uncertain"], ["a"])

    def test_finding_claimed_by_another_entry_leaves_stale(self) -> None:
        content = f"{IG}saropa_lints/a\nx();\n{IG}saropa_lints/a\ny();\n"
        result = self.statuses(content, [("a", 2)])
        self.assertEqual((result["live"], result["stale"]), (["a"], ["a"]))

    def test_file_wide_without_findings_is_stale(self) -> None:
        self.assertEqual(self.statuses(f"{IGF}saropa_lints/a\n", [])["stale"], ["a"])


class FileListTest(unittest.TestCase):
    """Listing the sources through git."""

    def test_non_ascii_names_survive(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            subprocess.run(["git", "init", "-q", folder], check=True)
            (root / "caf\u00e9.dart").write_text("", encoding="utf-8")
            with mock.patch.object(check, "ROOT", root):
                self.assertEqual(check.dart_files(), ["caf\u00e9.dart"])


class ScannerInputTest(unittest.TestCase):
    """Handing the file list to the Dart scanner."""

    def test_file_list_uses_the_system_code_page(self) -> None:
        done = subprocess.CompletedProcess([], 0, b"out", b"err")
        with mock.patch.object(check.subprocess, "run", return_value=done) as run:
            with mock.patch.object(check.locale, "getencoding", return_value="cp1252"):
                result = check.run_scanner(["dart"], ["caf\u00e9.dart"])
        self.assertEqual(run.call_args.kwargs["input"], b"caf\xe9.dart")
        self.assertEqual((result.stdout, result.stderr), ("out", "err"))


class ScanValidationTest(unittest.TestCase):
    """A scan that did not fully run must raise instead of returning nothing."""

    OK = "Loaded 2 rules from analysis_options.yaml\n"
    REPORT = json.dumps({"diagnostics": []})

    def read(self, code: int, out: str, err: str) -> list:
        """Validate a fake scan run that was asked to enable two rules."""
        return si.read_findings(subprocess.CompletedProcess([], code, out, err), 2)

    def test_good_run_returns_findings(self) -> None:
        self.assertEqual(self.read(0, self.REPORT, self.OK), [])

    def test_untrustworthy_runs_raise(self) -> None:
        cases = [
            (2, self.REPORT, self.OK),  # configuration error
            (0, "", self.OK),  # no report
            (0, self.REPORT, ""),  # nothing loaded
            (0, self.REPORT, "Loaded 1 rules from x\n"),  # rule not enabled
            (1, self.REPORT, self.OK + "  Skipping (could not resolve): a\n"),
            (1, self.REPORT, self.OK + '  Rule "a" failed on b: boom\n'),
            # the resolved scan hit its memory ceiling
            (1, self.REPORT, self.OK + "  Scan RSS (1600MB) exceeds limit, stopping early\n"),
        ]
        for code, out, err in cases:
            with self.subTest(err=err, code=code), self.assertRaises(si.ScanError):
                self.read(code, out, err)

    def test_config_enables_each_rule(self) -> None:
        self.assertIn("      a: true\n      b: true\n", si.build_config({"b", "a"}))


if __name__ == "__main__":
    unittest.main()
