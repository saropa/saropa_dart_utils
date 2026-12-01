import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/catalog/catalog.dart';
import 'package:saropa_scan/src/verify/verify.dart';
import 'package:saropa_scan/src/verify/samples.dart';
import 'package:test/test.dart';

CatalogEntry entry(String id, String pattern, String replacement, String recv, {String safety = 'safe', String import = 'package:saropa_dart_utils/u.dart'}) =>
    CatalogEntry(
      id: id,
      util: id,
      import: import,
      pattern: pattern,
      replacement: replacement,
      receiverType: recv,
      safety: safety,
      matcher: 'tokens',
    );

void main() {
  group('synthesise', () {
    test('infers receiver, argument and binder holes', () {
      final Synthesis s = synthesise(entry('x.any', r'$1.any(($2) => $3.endsWith($2))', r'$3.endsWithAny($1)', 'String')).synthesis!;
      final Map<String, String> types = <String, String>{for (final HoleSpec h in s.params) h.key: h.type};
      expect(types, <String, String>{'1': 'List<String>', '3': 'String'});
      expect(s.original, contains('(b2) =>'));
    });

    test('bare lambda parameters are parenthesised', () {
      final Synthesis s = synthesise(entry('x.nn', r'$1.where($2 => $2 != null)', r'$1.whereNotNull()', 'Iterable<T?>')).synthesis!;
      expect(s.original, contains('where((b2) =>'));
    });

    test('statement templates are detected', () {
      final Synthesis s = synthesise(entry('x.add', r'if ($1 != null) $2.add($1);', r'$2.addNotNull($1);', 'List<T>')).synthesis!;
      expect(s.statement, isTrue);
      expect(s.resultVariable, 'h2');
      expect(s.params.firstWhere((HoleSpec h) => h.key == '1').type, 'int?');
    });

    test('sample product is capped', () {
      final Synthesis s = synthesise(entry('x.lerp', r'$1 + ($2 - $1) * $3', r'lerp($1, $2, $3)', 'double')).synthesis!;
      expect(s.params.fold<int>(1, (int a, HoleSpec h) => a * h.literals.length), lessThanOrEqualTo(maxCombinations));
    });

    test('unknown receiver or regex is unsupported', () {
      expect(synthesise(entry('x.u', r'$1.foo()', r'$1.bar()', 'Widget')).unsupported, isNotNull);
      expect(
        synthesise(const CatalogEntry(id: 'r', util: '', import: '', pattern: 'a', matcher: 'regex')).unsupported,
        isNotNull,
      );
    });
  });

  test('divergenceKind classifies', () {
    expect(divergenceKind('THROWS:RangeError', 'String:""'), 'original-throws');
    expect(divergenceKind('int:0', 'double:0.0'), 'num-type');
    expect(divergenceKind('String:"a"', 'String:"b"'), 'value');
  });

  group('applyVerification', () {
    final Map<String, dynamic> report = <String, dynamic>{
      'rules': <String, dynamic>{
        'ok': <String, dynamic>{
          'patterns': <Map<String, dynamic>>[
            <String, dynamic>{'pattern': 'p', 'status': 'verified', 'samples': 12},
          ],
        },
        'bad': <String, dynamic>{
          'patterns': <Map<String, dynamic>>[
            <String, dynamic>{
              'pattern': 'p',
              'status': 'diverged',
              'divergedCount': 2,
              'divergences': <Map<String, dynamic>>[
                <String, dynamic>{'input': <String, String>{'1': "''"}, 'original': 'THROWS:RangeError', 'replacement': 'String:""'},
              ],
            },
          ],
        },
        'flutter': <String, dynamic>{
          'patterns': <Map<String, dynamic>>[
            <String, dynamic>{'pattern': 'p', 'status': 'unverifiable', 'reason': 'needs Flutter'},
          ],
        },
      },
    };
    CatalogEntry e(String id, String safety) => entry(id, 'p', 'r', 'String', safety: safety);

    test('downgrades diverged and unreported, keeps verified, never upgrades', () {
      final AppliedVerification r = applyVerificationDetailed(
        <CatalogEntry>[e('ok', 'safe'), e('bad', 'safe'), e('new', 'safe'), e('flutter', 'safe'), e('ok2', 'review')],
        report,
      );
      final Map<String, CatalogEntry> by = <String, CatalogEntry>{for (final CatalogEntry x in r.entries) x.id: x};
      expect(by['ok']!.safety, 'safe');
      expect(by['ok']!.notes, contains('12 synthesised samples'));
      expect(by['bad']!.safety, 'review');
      expect(by['bad']!.notes, contains('Downgraded from safe'));
      expect(by['new']!.safety, 'review');
      expect(by['flutter']!.safety, 'safe');
      expect(by['ok2']!.safety, 'review');
      expect(r.downgraded.keys, containsAll(<String>['bad|p', 'new|p']));
    });

    test('strict also downgrades unverifiable', () {
      final List<CatalogEntry> out = applyVerification(<CatalogEntry>[e('flutter', 'safe')], report, strict: true);
      expect(out.single.safety, 'review');
    });
  });

  group('verifyEntries end-to-end (fake util package)', () {
    late Directory root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('saropa_verify_test_');
      File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: saropa_dart_utils\nenvironment:\n  sdk: ">=3.0.0 <4.0.0"\n');
      Directory(p.join(root.path, 'lib')).createSync();
      File(p.join(root.path, 'lib', 'u.dart')).writeAsStringSync('''
extension U on String {
  String ensureSuffix2(String s) => endsWith(s) ? this : this + s;
  String badTrunc(int n) => length <= n ? this : substring(0, n);
}
''');
      File(p.join(root.path, 'lib', 'fl.dart')).writeAsStringSync("import 'package:flutter/widgets.dart';\nextension F on String { String f() => this; }\n");
    });
    tearDown(() => root.deleteSync(recursive: true));

    test('verified, diverged, unverifiable and compile-error outcomes', () async {
      final List<CatalogEntry> es = <CatalogEntry>[
        entry('s.ok', r'$1.endsWith($2) ? $1 : $1 + $2', r'$1.ensureSuffix2($2)', 'String'),
        entry('s.bad', r'$1.substring(0, $2)', r'$1.badTrunc($2)', 'String'),
        entry('s.fl', r'$1.trim()', r'$1.f()', 'String', import: 'package:saropa_dart_utils/fl.dart'),
        entry('s.broken', r'$1.trim()', r'$1.doesNotExist()', 'String'),
      ];
      final VerificationReport rep = await verifyEntries(es, repoRoot: root.path, fetchPackages: false, batchSize: 10, allowExec: true);
      final Map<String, String> st = <String, String>{for (final VerifyOutcome o in rep.outcomes) o.ruleId: o.status};
      expect(st, <String, String>{'s.ok': 'verified', 's.bad': 'diverged', 's.fl': 'unverifiable', 's.broken': 'error'});
      final Map<String, dynamic> j = rep.toJson();
      expect((j['rules'] as Map)['s.ok']['verified'], isTrue);
      expect(((j['rules'] as Map)['s.bad']['divergences'] as List).first['kind'], 'original-throws');
      expect(renderMarkdown(rep, es), contains('| `s.bad` | safe | diverged |'));
      // Round-trip through JSON + applyVerification.
      final List<CatalogEntry> applied = applyVerification(es, jsonDecode(jsonEncode(j)) as Map<String, dynamic>);
      final Map<String, String> safety = <String, String>{for (final CatalogEntry x in applied) x.id: x.safety};
      expect(safety['s.ok'], 'safe');
      expect(safety['s.bad'], 'review');
      expect(safety['s.broken'], 'review');
      expect(safety['s.fl'], 'safe');
    });
  });
}
