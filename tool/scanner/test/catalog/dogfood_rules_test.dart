// Positive + near-miss negative fixture for every rule in assets/catalog/seeds_dogfood.json,
// plus regression fixtures for the dogfood false positives (plans/scanner/DOGFOOD_FIXES.md).
// Run from the scanner package root: dart test -j 1 test/catalog/dogfood_rules_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

/// One rule fixture: [pos] must produce exactly one finding of [id] whose fix
/// text is [newText] (null = message-only rule); [neg] must produce none.
class DogCase {
  const DogCase(this.id, this.pattern, this.pos, this.newText, this.neg);
  final String id;
  final String pattern;
  final String pos;
  final String? newText;
  final String neg;
}

const List<String> _tiers = <String>['safe', 'review'];
const String _dir = 'assets/catalog';

late List<CatalogEntry> dogEntries;
late CatalogMatcher dogMatcher;
late CatalogMatcher allMatcher;
late List<Map<String, dynamic>> allRaw;

List<Map<String, dynamic>> _rawEntries(String file) =>
    ((jsonDecode(File('$_dir/$file').readAsStringSync())
            as Map<String, dynamic>)['entries'] as List<dynamic>)
        .cast<Map<String, dynamic>>();

CatalogEntry entryFor(DogCase c) =>
    dogEntries.singleWhere((e) => e.id == c.id && e.pattern == c.pattern);

List<Finding> scanDog(String src) => dogMatcher.scanSource(src, 'lib/t.dart');
List<Finding> scanAll(String src) => allMatcher.scanSource(src, 'lib/t.dart');

String applyEdit(String src, Edit e) {
  final info = parseString(content: src, throwIfDiagnostics: false).lineInfo;
  final from =
      info.getOffsetOfLine(e.range.startLine - 1) + e.range.startCol - 1;
  final to = info.getOffsetOfLine(e.range.endLine - 1) + e.range.endCol - 1;
  return src.replaceRange(from, to, e.newText);
}

/// Rules whose syntactic shape also matches other receiver types (String/Map/Set).
const List<String> _ambiguous = <String>[
  'list.orDefault',
  'list.nullIfEmpty',
  'list.isListNullOrEmpty',
  'list.isNotListNullOrEmpty',
];

void main() {
  setUpAll(() {
    dogEntries =
        _rawEntries('seeds_dogfood.json').map(CatalogEntry.fromJson).toList();
    // Isolated from the other catalog files so overlap resolution does not hide a rule.
    dogMatcher = CatalogMatcher(dogEntries);
    final files = <String>[
      'seeds.json',
      'seeds_collections.json',
      'seeds_datetime.json',
      'seeds_misc.json',
      'seeds_string.json',
      'seeds_dogfood.json',
    ];
    allRaw = <Map<String, dynamic>>[for (final f in files) ..._rawEntries(f)];
    allMatcher = CatalogMatcher(allRaw.map(CatalogEntry.fromJson).toList());
  });

  test('catalog file is well formed', () {
    expect(dogEntries.length, _cases.length);
    final keys = <String>{};
    for (final e in dogEntries) {
      expect(e.matcher, 'tokens', reason: e.id);
      expect(_tiers, contains(e.safety), reason: e.id);
      expect(e.confidence, inInclusiveRange(0.3, 1.0), reason: e.id);
      expect(e.message, isNotEmpty, reason: e.id);
      expect(e.import, startsWith('package:saropa_dart_utils/'), reason: e.id);
      expect(
        keys.add('${e.id}|${e.pattern}'),
        isTrue,
        reason: 'duplicate ${e.id} ${e.pattern}',
      );
      if (e.safety == 'safe')
        expect(e.confidence, greaterThanOrEqualTo(0.45), reason: e.id);
    }
  });

  test('every entry has a fixture', () {
    final fixtured = _cases.map((c) => '${c.id}|${c.pattern}').toSet();
    for (final e in dogEntries) {
      expect(
        fixtured,
        contains('${e.id}|${e.pattern}'),
        reason: 'no fixture for ${e.id} ${e.pattern}',
      );
    }
  });

  test('imports and util members exist in lib/ when the repo is available', () {
    final libDir =
        <String>['../../lib', '../lib', 'lib'].map(Directory.new).firstWhere(
              (d) => File('${d.path}/list/list_extensions.dart').existsSync(),
              orElse: () => Directory('/nonexistent'),
            );
    if (!libDir.existsSync()) {
      markTestSkipped('saropa_dart_utils lib/ not found next to the scanner');
      return;
    }
    for (final e in dogEntries) {
      final rel = e.import.substring('package:saropa_dart_utils/'.length);
      final f = File('${libDir.path}/$rel');
      expect(f.existsSync(), isTrue, reason: '${e.id}: missing ${e.import}');
      final text = f.readAsStringSync();
      final parts = e.util.split('.');
      expect(parts, hasLength(2), reason: e.id);
      expect(
        text,
        contains('extension ${parts[0]}'),
        reason: '${e.id}: ${parts[0]} not in $rel',
      );
      expect(
        text,
        contains(parts[1]),
        reason: '${e.id}: ${parts[1]} not in $rel',
      );
    }
  });

  for (final c in _cases) {
    group('${c.id} :: ${c.pattern}', () {
      test('positive', () {
        final fs = scanDog(c.pos).where((f) => f.ruleId == c.id).toList();
        expect(
          fs,
          hasLength(1),
          reason: 'expected exactly one ${c.id} finding in: ${c.pos}',
        );
        final f = fs.single;
        final e = entryFor(c);
        expect(f.confidence, e.confidence);
        if (c.newText == null) {
          expect(f.fix, isNull);
          return;
        }
        final fix = f.fix!;
        expect(fix.safety, e.safety);
        expect(fix.edits.single.newText, c.newText);
        expect(fix.addImports, <String>[e.import]);
        final fixed = applyEdit(c.pos, fix.edits.single);
        expect(
          parseString(content: fixed, throwIfDiagnostics: false).errors,
          isEmpty,
          reason: 'fixed code must parse: $fixed',
        );
      });

      test('negative near-miss', () {
        expect(
          scanDog(c.neg).where((f) => f.ruleId == c.id),
          isEmpty,
          reason: c.neg,
        );
      });
    });
  }

  group('false-positive regressions (real snippets from the dogfood corpora)',
      () {
    // Each snippet is a minimal copy of a wrong-type or wrong-intent hit. The default
    // display tier is confidence >= 0.5, so "must not flag" means: nothing at >= 0.5.
    const Map<String, String> falsePositives = <String, String>{
      'AppFlowy mobile_home_page_header.dart:228 (String receiver, list.orDefault)':
          r"""String f(String name, String fallback) => name.isEmpty ? fallback : name;""",
      'Butterfly file_system.dart:187 (String receiver, list.orDefault)':
          r"""String f(String pattern) => pattern.isEmpty ? kDefaultFileName : pattern;""",
      'rustdesk ab_model.dart:1207 (String field, list.orDefault)':
          r"""String f(Peer r, Peer p) => r.hash.isEmpty ? p.hash : r.hash;""",
      'rustdesk desktop_setting_page.dart:3381 (String, list.nullIfEmpty)':
          r"""String? f(String proxyMsg) => proxyMsg.isNotEmpty ? proxyMsg : null;""",
      'dio cookie_mgr.dart:81 (String, list.nullIfEmpty)':
          r"""String? f(String cookies) => cookies.isEmpty ? null : cookies;""",
      'Butterfly thumbnail.dart:55 (hit-test radius, isCloseTo)':
          r"""bool f(Offset offset, Rect rect, double hitRegion) => (offset.dy - rect.top).abs() < hitRegion;""",
      'Butterfly area.dart:106 (aspect ratio literal, isCloseTo)':
          r"""bool f(double r, double c) => (r - c).abs() < 0.01;""",
      'immich/aves String null-or-empty (isNotListNullOrEmpty)':
          r"""bool f(String? text) => text != null && text.isNotEmpty;""",
      'aves address.dart:55 (String, isNotListNullOrEmpty)':
          r"""bool f(String? countryName) => countryName?.isNotEmpty == true;""",
      'Butterfly toolbar.dart (null-aware chain, `?.x ?? []` is not `.orEmpty()`)':
          r"""List<Tool> f(Bloc bloc) => bloc.state.info?.tools ?? [];""",
      'aves/AppFlowy null-aware numeric default ((a?.v ?? 0) > 0 is bool, not bool?)':
          r"""bool f(Count? count) => (count?.value ?? 0) > 0;""",
      'aves entry.dart:368 (null-aware double != 0)':
          r"""bool f(Meta? m) => (m?.latitude ?? 0) != 0;""",
      'wger step_1_basics.dart:59 (Iterable, null fallback, firstOrCompute)':
          r"""Lang? f(Iterable<Lang> matched) => matched.isNotEmpty ? matched.first : null;""",
      'aves cropper.dart:599 (reduce(max) is double, maxOfMany is num?)':
          r"""double f(Set<double> dySet) => dySet.reduce(max);""",
      'aves favourites.dart:74 (Map receiver, nullIfEmpty)':
          r"""Map<String, Object>? f(Map<String, Object> jsonMap) => jsonMap.isNotEmpty ? jsonMap : null;""",
      'rustdesk model.dart:1648 (toIntJson truncates doubles, tryParse does not)':
          r"""int? f(Object scaledWidth) => int.tryParse(scaledWidth.toString());""",
      'wger spark.dart:150 (empty throws vs null, averageBy)':
          r"""double f(List<P> a) => a.map((e) => e.v).average;""",
    };
    falsePositives.forEach((name, src) {
      test(name, () {
        final shown = scanAll(src).where((f) => f.confidence >= 0.5).toList();
        expect(
          shown,
          isEmpty,
          reason:
              'default-tier finding: ${shown.map((f) => '${f.ruleId} ${f.confidence}').join(', ')}',
        );
      });
    });

    test(
      'type-ambiguous rules are below the default tier and marked needsResolve',
      () {
        for (final id in _ambiguous) {
          final raws = allRaw
              .where(
                (j) =>
                    j['id'] == id && (j['matcher'] ?? 'reference') == 'tokens',
              )
              .toList();
          expect(raws, isNotEmpty, reason: id);
          for (final j in raws) {
            expect(j['needsResolve'], isTrue, reason: '$id ${j['pattern']}');
            expect(
              (j['confidence'] as num).toDouble(),
              lessThan(0.5),
              reason: '$id ${j['pattern']}',
            );
            expect(
              (j['resolvedConfidence'] as num).toDouble(),
              greaterThan(0.0),
              reason: '$id ${j['pattern']}',
            );
          }
        }
      },
    );

    test(
        'Duration(days) arithmetic is shown at the 0.5 floor with the DST warning',
        () {
      final fs = scanAll(
        r'DateTime f(DateTime now) => now.add(const Duration(days: 30));',
      ).where((f) => f.ruleId == 'datetime.addDays').toList();
      expect(fs, hasLength(1));
      expect(fs.single.confidence, 0.5);
      final raw = allRaw.firstWhere(
        (j) =>
            j['id'] == 'datetime.addDays' &&
            (j['pattern'] as String).contains('const Duration'),
      );
      expect(raw['notes'], contains('DST'));
    });

    test('behaviour-changing equivalents are below the default tier', () {
      for (final j in allRaw) {
        final id = j['id'] as String;
        if (id == 'iterable.averageBy' || id == 'num.average') {
          expect(
            (j['confidence'] as num).toDouble(),
            lessThan(0.5),
            reason: '$id ${j['pattern']}',
          );
        }
      }
    });
  });

  group('true positives still reported (List receivers, named tolerances)', () {
    test(
        'List orDefault / nullIfEmpty are found at review tier with a parseable fix',
        () {
      // nullIfEmpty has a String twin (string.nullIfEmpty); the higher-confidence twin wins the overlap,
      // so only the id family is asserted there.
      for (final src in <String>[
        r'List<int> f(List<int> a, List<int> d) => a.isEmpty ? d : a;',
        r'List<int>? f(List<int> a) => a.isNotEmpty ? a : null;',
      ]) {
        final fs = scanAll(src)
            .where(
              (f) =>
                  f.ruleId.endsWith('.orDefault') ||
                  f.ruleId.endsWith('.nullIfEmpty'),
            )
            .toList();
        expect(fs, hasLength(1), reason: src);
        if (fs.single.ruleId.endsWith('.orDefault'))
          expect(fs.single.confidence, lessThan(0.5));
        expect(fs.single.fix, isNotNull);
        expect(fs.single.fix!.safety, 'review');
        final fixed = applyEdit(src, fs.single.fix!.edits.single);
        expect(
          parseString(content: fixed, throwIfDiagnostics: false).errors,
          isEmpty,
          reason: fixed,
        );
      }
    });

    test('named tolerance beats the low-confidence generic isCloseTo rule', () {
      final fs = scanAll(
        r'bool f(double a, double b) => (a - b).abs() < precisionErrorTolerance;',
      ).where((f) => f.ruleId == 'double.isCloseTo').toList();
      expect(fs, hasLength(1));
      expect(fs.single.confidence, greaterThanOrEqualTo(0.5));
    });

    test(
        'capitalize guard form wins over the plain concatenation rule (safe tier)',
        () {
      final fs = scanAll(
        r'String f(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);',
      ).where((f) => f.ruleId == 'string.capitalize').toList();
      expect(fs, hasLength(1));
      expect(fs.single.fix!.edits.single.newText, 's.capitalize()');
      expect(fs.single.fix!.safety, 'safe');
    });
  });
}

const List<DogCase> _cases = <DogCase>[
  DogCase(
    "iterable.groupBy",
    "for (final \$1 in \$2) { \$3.putIfAbsent(\$4, () => []).add(\$1); }",
    "void f(List<E> xs, Map<int, List<E>> m) { for (final e in xs) { m.putIfAbsent(e.k, () => []).add(e); } }",
    null,
    "void f(List<E> xs, Map<int, List<E>> m) { for (final e in xs) { m.putIfAbsent(e.k, () => []).add(e.v); } }",
  ),
  DogCase(
    "iterable.groupBy",
    "for (final \$1 in \$2) \$3.putIfAbsent(\$4, () => []).add(\$1);",
    "void f(List<E> xs, Map<int, List<E>> m) { for (final e in xs) m.putIfAbsent(e.k, () => []).add(e); }",
    null,
    "void f(List<E> xs, Map<int, List<E>> m) { for (final e in xs) m.putIfAbsent(e.k, () => []).add(e.v); }",
  ),
  DogCase(
    "iterable.groupBy",
    "for (final \$1 in \$2) { \$3.putIfAbsent(\$4, () => <\$5>[]).add(\$1); }",
    "void f(List<E> xs, Map<int, List<E>> m) { for (final e in xs) { m.putIfAbsent(e.k, () => <E>[]).add(e); } }",
    null,
    "void f(List<E> xs, Map<int, List<E>> m) { for (final e in xs) { m.putIfAbsent(e.k, () => <E>{}).add(e); } }",
  ),
  DogCase(
    "iterable.groupByTransform",
    "for (final \$1 in \$2) { \$3.putIfAbsent(\$4, () => []).add(\$1.\$5); }",
    "void f(List<E> xs, Map<int, List<int>> m) { for (final e in xs) { m.putIfAbsent(e.k, () => []).add(e.v); } }",
    null,
    "void f(List<E> xs, Map<int, List<int>> m) { for (final e in xs) { m.putIfAbsent(e.k, () => []).add(e); } }",
  ),
  DogCase(
    "iterable.groupByTransform",
    "for (final \$1 in \$2) \$3.putIfAbsent(\$4, () => []).add(\$1.\$5);",
    "void f(List<E> xs, Map<int, List<int>> m) { for (final e in xs) m.putIfAbsent(e.k, () => []).add(e.v); }",
    null,
    "void f(List<E> xs, Map<int, List<int>> m) { for (final e in xs) m.putIfAbsent(e.k, () => []).addAll(e.vs); }",
  ),
  DogCase(
    "iterable.groupByTransform",
    "for (final \$1 in \$2) { \$3.putIfAbsent(\$4, () => []).add(\$5(\$1)); }",
    "void f(List<E> xs, Map<int, List<B>> m) { for (final e in xs) { m.putIfAbsent(e.k, () => []).add(toBucket(e)); } }",
    null,
    "void f(List<E> xs, Map<int, List<B>> m) { for (final e in xs) { m.putIfAbsent(e.k, () => []).add(toBucket(x)); } }",
  ),
  DogCase(
    "object.mapNonNull",
    "\$1 == null ? null : \$2(\$1)",
    "Uri? f(String? s) => s == null ? null : Uri.parse(s);",
    "s.mapNonNull((value) => Uri.parse(value))",
    "Uri? f(Map<String, String?> j) => j['k'] == null ? null : Uri.parse(j['k']);",
  ),
  DogCase(
    "object.mapNonNull",
    "\$1 != null ? \$2(\$1) : null",
    "int? f(String? s) => s != null ? int.parse(s) : null;",
    "s.mapNonNull((value) => int.parse(value))",
    "int? f(String? s) => s != null ? int.parse(s) : -1;",
  ),
  DogCase(
    "string.capitalize",
    "\$1.isEmpty ? \$1 : \$1[0].toUpperCase() + \$1.substring(1)",
    "String f(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);",
    "s.capitalize()",
    "String f(String s, String t) => s.isEmpty ? t : s[0].toUpperCase() + s.substring(1);",
  ),
  DogCase(
    "string.capitalize",
    "\$1.isNotEmpty ? \$1[0].toUpperCase() + \$1.substring(1) : ''",
    "String f(String s) => s.isNotEmpty ? s[0].toUpperCase() + s.substring(1) : '';",
    "s.capitalize()",
    "String f(String s) => s.isNotEmpty ? s[0].toUpperCase() + s.substring(1) : '-';",
  ),
  DogCase(
    "string.capitalize",
    "\$1[0].toUpperCase() + \$1.substring(1).toLowerCase()",
    "String f(String s) => s[0].toUpperCase() + s.substring(1).toLowerCase();",
    "s.capitalize(makeLowerCaseRemaining: true)",
    "String f(String s) => s[0].toUpperCase() + s.substring(1).toUpperCase();",
  ),
  DogCase(
    "string.capitalize",
    "\$1.substring(0, 1).toUpperCase() + \$1.substring(1).toLowerCase()",
    "String f(String s) => s.substring(0, 1).toUpperCase() + s.substring(1).toLowerCase();",
    "s.capitalize(makeLowerCaseRemaining: true)",
    "String f(String s) => s.substring(0, 2).toUpperCase() + s.substring(1).toLowerCase();",
  ),
  DogCase(
    "list.takeSafe",
    "\$1.sublist(0, min(\$2, \$1.length))",
    "List<int> f(List<int> a, int n) => a.sublist(0, min(n, a.length));",
    "a.takeSafe(n, ignoreZeroOrLess: false)",
    "List<int> f(List<int> a, List<int> b, int n) => b.sublist(0, min(n, a.length));",
  ),
  DogCase(
    "list.takeSafe",
    "\$1.sublist(0, math.min(\$2, \$1.length))",
    "List<int> f(List<int> a, int n) => a.sublist(0, math.min(n, a.length));",
    "a.takeSafe(n, ignoreZeroOrLess: false)",
    "List<int> f(List<int> a, List<int> b, int n) => b.sublist(0, math.min(n, a.length));",
  ),
  DogCase(
    "list.takeSafe",
    "\$1.sublist(0, min(\$1.length, \$2))",
    "List<int> f(List<int> a, int n) => a.sublist(0, min(a.length, n));",
    "a.takeSafe(n, ignoreZeroOrLess: false)",
    "List<int> f(List<int> a, List<int> b, int n) => b.sublist(0, min(a.length, n));",
  ),
  DogCase(
    "double.isCloseTo",
    "(\$1 - \$2).abs() < epsilon",
    "bool f(double a, double b) => (a - b).abs() < epsilon;",
    "a.isCloseTo(b, absoluteTolerance: epsilon)",
    "bool f(double a, double b) => (a - b).abs() < epsilon2;",
  ),
  DogCase(
    "double.isCloseTo",
    "(\$1 - \$2).abs() < tolerance",
    "bool f(double a, double b) => (a - b).abs() < tolerance;",
    "a.isCloseTo(b, absoluteTolerance: tolerance)",
    "bool f(double a, double b) => (a - b).abs() < tolerance2;",
  ),
  DogCase(
    "double.isCloseTo",
    "(\$1 - \$2).abs() < precisionErrorTolerance",
    "bool f(double a, double b) => (a - b).abs() < precisionErrorTolerance;",
    "a.isCloseTo(b, absoluteTolerance: precisionErrorTolerance)",
    "bool f(double a, double b) => (a - b).abs() < precisionErrorTolerance2;",
  ),
  DogCase(
    "double.isCloseTo",
    "(\$1 - \$2).abs() < 1e-6",
    "bool f(double a, double b) => (a - b).abs() < 1e-6;",
    "a.isCloseTo(b, absoluteTolerance: 1e-6)",
    "bool f(double a, double b) => (a - b).abs() < 0.5;",
  ),
  DogCase(
    "double.isCloseTo",
    "(\$1 - \$2).abs() < 1e-9",
    "bool f(double a, double b) => (a - b).abs() < 1e-9;",
    "a.isCloseTo(b, absoluteTolerance: 1e-9)",
    "bool f(double a, double b) => (a - b).abs() < 0.5;",
  ),
];
