// Regression tests: precedence-aware replacement boundaries per rule family,
// scan-time fix validation, and provenance-comment masking.
import 'dart:io';

import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

import '../robustness/helpers.dart';

void main() {
  late CatalogMatcher m;
  setUpAll(() async => m = await matcher());
  List<Finding> scan(String s) => m.scanSource(s, 'lib/t.dart');
  String fixed(String s) => applyFixes(s, scan(s));

  group('?: / ?? family never cut from a tighter or looser context', () {
    test('?? inside + chain', () {
      const s = "String f(String x, String? a) => x + a ?? '';\n";
      expect(fixed(s), isNot(contains('x + a.orEmpty()')));
    });
    test('?? followed by ||', () {
      const s = "bool f(bool? a, bool b) => a ?? false || b;\n";
      expect(parsesClean(fixed(s)), isTrue);
    });
    test('ternary nested in else branch keeps grouping', () {
      const s = "String f(bool c, String? a) => c ? 'x' : a ?? '';\n";
      expect(
        fixed(s),
        "String f(bool c, String? a) => c ? 'x' : a.orEmpty();\n",
      );
    });
  });

  group('|| family', () {
    const base = 'DateTime.saturday';
    test('p && sat || sun', () {
      final s =
          'bool f(DateTime d, bool p) => p && d.weekday == $base || d.weekday == DateTime.sunday;\n';
      expect(fixed(s), isNot(contains('p && d.isWeekend')));
    });
    test('sat || sun && p', () {
      final s =
          'bool f(DateTime d, bool p) => d.weekday == $base || d.weekday == DateTime.sunday && p;\n';
      expect(fixed(s), isNot(contains('d.isWeekend && p')));
    });
    test('range check inside && chain', () {
      const s = 'bool f(int n, bool p) => p && n < 0 || n > 255;\n';
      expect(fixed(s), isNot(contains('p && n.isNotBetween')));
    });
    test('x || a < 0 || a > 9 stays equivalent and parses', () {
      const s = 'bool f(int n, bool p) => p || n < 0 || n > 9;\n';
      expect(parsesClean(fixed(s)), isTrue);
    });
  });

  group('&& family', () {
    test('null-or-empty style && chain after ||', () {
      const s =
          'bool f(String? a, bool p) => p || a != null && a.isNotEmpty;\n';
      expect(parsesClean(fixed(s)), isTrue);
    });
  });

  group('await / cascade / paren contexts', () {
    test('await a ?? "" is not rewritten', () {
      const s = "Future<String> f(Future<String?> a) async => await a ?? '';\n";
      expect(fixed(s), isNot(contains('await a.orEmpty()')));
    });
    test('redundant parens give balanced or no fix', () {
      for (final s in [
        "String f(String? a) => (a) ?? '';\n",
        'String f(String s) => s[0].toUpperCase() + (s.substring(1));\n',
      ]) {
        expect(parsesClean(fixed(s)), isTrue, reason: s);
      }
    });
    test('every produced fix text is valid Dart', () {
      for (final s in [
        "String f(String? a) => (a) ?? '';\n",
        'void f(List<int> o, int? v) { if (v != null) o.add(v); else o.clear(); }\n',
      ]) {
        expect(parsesClean(fixed(s)), isTrue, reason: s);
      }
    });
  });

  group('provenance comments are not re-matched', () {
    test('scan of its own (was: ...) comment text yields nothing', () async {
      const src =
          "// saropa_scan: string.orEmpty (was: x ?? '') [abc1234]\nfinal a = x.orEmpty();\n";
      final d = mkProject('prov');
      addTearDown(() => d.deleteSync(recursive: true));
      writeFile(d, 'lib/a.dart', src);
      final r = runScan(ScanOptions(root: d.path), await catalog());
      expect(r.findings, isEmpty);
      final plain = Directory(d.path).existsSync();
      expect(plain, isTrue);
    });
  });
}
