import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

late List<CatalogEntry> catalog;
late CatalogMatcher matcher;

List<Finding> scan(String src) => matcher.scanSource(src, 'lib/t.dart');

void main() {
  setUpAll(() async {
    catalog = loadCatalog(await defaultCatalogDir());
    matcher = CatalogMatcher(catalog);
  });

  test('catalog loads seeds and generated entries', () {
    expect(catalog.where((e) => e.isMatchable).length, greaterThan(40));
    expect(
      catalog.any(
        (e) =>
            e.id == 'string.capitalize' &&
            e.import.startsWith('package:saropa_dart_utils/'),
      ),
      isTrue,
    );
    expect(catalog.any((e) => e.matcher == 'reference'), isTrue);
  });

  test('capitalize is replaced with fix edit and import', () {
    final f = scan('String c(String s) => s[0].toUpperCase() + s.substring(1);')
        .single;
    expect(f.ruleId, 'string.capitalize');
    expect(f.fix!.edits.single.newText, 's.capitalize()');
    expect(f.fix!.addImports, [
      'package:saropa_dart_utils/string/string_case_extensions.dart',
    ]);
    expect(f.range.startLine, 1);
    expect(f.range.startCol, 23);
    expect(f.kind, 'replaceable');
  });

  test('import is not re-added when already present', () {
    final f = scan(
      "import 'package:saropa_dart_utils/string/string_case_extensions.dart';\n"
      'String c(String s) => s[0].toUpperCase() + s.substring(1);',
    ).single;
    expect(f.fix!.addImports, isEmpty);
    expect(f.range.startLine, 2);
  });

  test('same-hole consistency: different receivers do not match', () {
    expect(
      scan(
        'String c(String s, String t) => s[0].toUpperCase() + t.substring(1);',
      ),
      isEmpty,
    );
  });

  test(
    'operand holes backtrack (ensurePrefix) and args holes take lambdas',
    () {
      final f = scan(
        'String p(String n, String x) => n.startsWith(x) ? n : x + n;',
      );
      expect(f.single.fix!.edits.single.newText, 'n.ensurePrefix(x)');
      final g = scan('int c(List<int> xs) => xs.where((x) => x > 1).length;')
          .single;
      expect(g.fix!.edits.single.newText, 'xs.countWhere((x) => x > 1)');
    },
  );

  test('statement pattern: addNotNull', () {
    final f = scan(
      'void f(List<int> o, int? v) { if (v != null) o.add(v); print(o); }',
    ).single;
    expect(f.fix!.edits.single.newText, 'o.addNotNull(v);');
  });

  test('precedence guard: no match when preceded by a tighter operator', () {
    expect(
      scan(
        'bool f(bool p, String a, String b) => p && a.startsWith(b) ? true : false;',
      ),
      isEmpty,
    );
    expect(scan('int f(int a, int x) => 2 * (a == 0 ? 0 : a / x);'), isEmpty);
  });

  test('regex rules produce message-only findings', () {
    final fs = scan('bool l(int y) => y % 4 == 0 && y % 100 != 0;');
    expect(fs.single.ruleId, 'datetime.isLeapYear');
    expect(fs.single.fix, isNull);
  });

  test('regex rules ignore comments', () {
    expect(scan('// x.isNullOrEmpty is deprecated\nvoid f() {}'), isEmpty);
    expect(
      scan('bool f(String? x) => x.isNullOrEmpty;').single.severity,
      'warning',
    );
  });

  test('inline and file suppression', () {
    final dir = Directory(p.join('test', 'fixtures', 'sample', 'lib'));
    final b = scan(File(p.join(dir.path, 'b.dart')).readAsStringSync());
    expect(b, isEmpty);
    final a = scan(File(p.join(dir.path, 'a.dart')).readAsStringSync());
    expect(
      a.map((f) => f.ruleId),
      isNot(contains('string.containsIgnoreCase')),
    );
    expect(
      a.map((f) => f.ruleId),
      containsAll([
        'string.capitalize',
        'datetime.isSameDay',
        'list.lastOrNull',
      ]),
    );
  });

  test('severity override, off and ignore rules, minConfidence', () {
    const src = "String f(String? v) => v ?? '';";
    expect(
      matcher
          .scanSource(src, 'a.dart', severities: {'string.orEmpty': 'warning'})
          .single
          .severity,
      'warning',
    );
    expect(
      matcher.scanSource(src, 'a.dart', severities: {'string.orEmpty': 'off'}),
      isEmpty,
    );
    expect(
      matcher.scanSource(src, 'a.dart', ignoreRules: {'string.orEmpty'}),
      isEmpty,
    );
    expect(matcher.scanSource(src, 'a.dart', minConfidence: 0.95), isEmpty);
  });

  test('edits of different findings never overlap', () {
    final src = File('test/fixtures/sample/lib/a.dart').readAsStringSync();
    final edits = [for (final f in scan(src)) ...?f.fix?.edits];
    for (var i = 0; i < edits.length; i++) {
      for (var j = i + 1; j < edits.length; j++) {
        expect(edits[i].range.overlaps(edits[j].range), isFalse);
      }
    }
  });

  test('applying edits yields valid replacement text', () {
    const src =
        'bool s(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;';
    final f = scan(src).single;
    final e = f.fix!.edits.single;
    final lines = src;
    final start = e.range.startCol - 1;
    final end = e.range.endCol - 1;
    expect(
      lines.replaceRange(start, end, e.newText),
      'bool s(DateTime a, DateTime b) => a.isSameDay(b);',
    );
  });

  test('generator derives reference entries from lib/', () {
    final tmp = Directory.systemTemp.createTempSync('gen');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
    Directory(p.join(tmp.path, 'lib', 'string')).createSync(recursive: true);
    File(p.join(tmp.path, 'lib', 'string', 'x.dart')).writeAsStringSync('''
extension StringX on String {
  /// Does a thing.
  bool get isFoo => true;
  String bar(int n) => this;
  String _hidden() => this;
}
double lerp2(double a, double b) => a;
''');
    final entries = generateCatalog(Directory(p.join(tmp.path, 'lib')));
    expect(
      entries.map((e) => e.util),
      containsAll(['StringX.isFoo', 'StringX.bar', 'lerp2']),
    );
    expect(entries.map((e) => e.util), isNot(contains('StringX._hidden')));
    final foo = entries.firstWhere((e) => e.util == 'StringX.isFoo');
    expect(foo.import, 'package:demo/string/x.dart');
    expect(foo.receiverType, 'String');
    expect(foo.message, 'Does a thing.');
  });
}
