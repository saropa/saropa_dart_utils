import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/tests_delta/delta.dart';
import 'package:saropa_scan/src/tests_delta/dup_tests.dart';
import 'package:saropa_scan/src/tests_delta/test_parser.dart';
import 'package:saropa_scan/src/tests_delta/upstream.dart';
import 'package:saropa_scan/src/tests_delta/util_index.dart';
import 'package:test/test.dart';

final String fx = p.absolute('test/fixtures/tests_delta');

/// Copies a fixture tree, dropping the `.txt` suffix (so `dart test` does not run fixture tests).
void materialise(Directory from, Directory to) {
  for (final e in from.listSync(recursive: true)) {
    if (e is! File) continue;
    var rel = p.relative(e.path, from: from.path);
    if (rel.endsWith('.txt')) rel = rel.substring(0, rel.length - 4);
    final dest = File(p.join(to.path, rel))..parent.createSync(recursive: true);
    dest.writeAsStringSync(e.readAsStringSync());
  }
}

const CatalogEntry entry = CatalogEntry(
  id: 'string.isNullOrEmpty',
  util: 'StringNullExt.isNullOrEmpty',
  import: 'package:saropa_dart_utils/string/string_extensions.dart',
  replacement: r'$1.isNullOrEmpty',
);

Future<(int, String, String)> cli(List<String> args) async {
  final o = StringBuffer();
  final e = StringBuffer();
  final code = await runCli(args, out: o, err: e);
  return (code, o.toString(), e.toString());
}

void main() {
  late Directory tmp;
  late String proj;
  late UtilTestsIndex index;
  late String findingsPath;

  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('tdelta');
    proj = p.join(tmp.path, 'acme_app');
    materialise(Directory(p.join(fx, 'proj')), Directory(proj));
    final util = p.join(tmp.path, 'util');
    materialise(Directory(p.join(fx, 'util')), Directory(util));
    index = buildUtilTestsIndex(util);
    findingsPath = p.join(proj, 'findings.json');
    File(p.join(fx, 'findings.json')).copySync(findingsPath);
  });
  tearDownAll(() => tmp.deleteSync(recursive: true));

  TestsDeltaResult analyze() => analyzeTests(
        root: proj,
        findings: readFindings(File(findingsPath).readAsStringSync()),
        catalog: <CatalogEntry>[entry],
        index: index,
      );

  Map<String, TestDelta> byTitle(TestsDeltaResult r) => <String, TestDelta>{
        for (final d in r.records.single.deltas)
          '${d.file.path}|${d.test.title}': d,
      };

  group('case extraction', () {
    test('literals, opaque args, throws and matchers', () {
      final f = parseTestFile('t_test.dart', r'''
void main() {
  group('g', () {
    test('a', () {
      expect(foo('x', 2), 'y');
      expect(''.bar, isEmpty);
      expect(() => baz(-1), throwsA(isA<ArgumentError>()));
      expect(foo(v), true);
      expect('a'.pad(width: 3), equals('  a'));
      expect(foo(const [1, 2]), [3]);
    });
  });
}
''')!;
      final c = f.tests.single.cases;
      expect(f.tests.single.groups, <String>['g']);
      expect(c[0].inputs, <String>["'x'", '2']);
      expect(c[0].out, "'y'");
      expect(c[1].member, 'bar');
      expect(c[1].inputs, <String>["''"]);
      expect(c[1].out, 'isEmpty');
      expect(c[2].out, 'throws:ArgumentError');
      expect(c[2].inputs, <String>['-1']);
      expect(c[3].inputs, isNull, reason: 'variable argument is opaque');
      expect(c[4].inputs, <String>["'a'", 'width: 3']);
      expect(c[5].inputs, <String>['[1, 2]']);
    });

    test('mocks and goldens are flagged', () {
      final f = parseTestFile(
        't_test.dart',
        "void main() { test('m', () { when(x.a()).thenReturn(1); verify(x.a()); }); }",
      )!;
      expect(f.tests.single.flags, containsAll(<String>['mock', 'verify']));
    });
  });

  group('util tests index', () {
    test('builds compact hashed cases and classes', () {
      final m = index.members['isNullOrEmpty']!;
      expect(m.cases, hasLength(4));
      expect(m.classes, containsAll(<String>['empty', 'whitespace', 'null']));
      expect(
        m.cases.first.title,
        'should return true when empty',
        reason: 'numeric prefix stripped',
      );
      expect(m.cases.first.inHash, hasLength(8));
    });

    test('json round trip and lookup statuses', () {
      final again = UtilTestsIndex.fromJson(
        jsonDecode(jsonEncode(index.toJson())) as Map<String, dynamic>,
      );
      expect(again.caseCount, index.caseCount);
      expect(
        again.lookup('isNullOrEmpty', <String>["''"], 'true').status,
        'covered',
      );
      expect(
        again.lookup('isNullOrEmpty', <String>["' '"], 'true').status,
        'diff',
      );
      expect(
        again.lookup('isNullOrEmpty', <String>["'é'"], 'false').status,
        'novel',
      );
      expect(
        again.lookup('isNullOrEmpty', <String>["'xyz'"], 'false').status,
        'other',
      );
      expect(again.lookup('nope', <String>["''"], 'true').status, 'unknown');
    });

    test('shipped asset index exists and covers the util suite', () async {
      final f = File('assets/catalog/$utilTestsIndexFile');
      expect(f.existsSync(), isTrue);
      final idx = UtilTestsIndex.fromJson(
        jsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
      );
      expect(idx.members.length, greaterThan(100));
      expect(f.lengthSync(), lessThan(1500000));
    });
  });

  group('mapping and classification', () {
    test('classes per fixture test', () {
      final r = analyze();
      final d = byTitle(r);
      String cls(String k) => d[k]!.cls;
      expect(
        cls('test/u_test.dart|blank returns true for empty string'),
        'redundant',
      );
      expect(cls('test/u_test.dart|blank returns false for text'), 'redundant');
      expect(
        cls('test/u_test.dart|blank handles unicode'),
        'upstream-candidate',
      );
      expect(
        cls('test/u_test.dart|blank treats a space as blank'),
        'behaviour-diff',
      );
      expect(cls('test/u_test.dart|blank other text'), 'retarget');
      expect(cls('test/u_test.dart|blank with variable input'), 'opaque');
      expect(
        cls('test/mocks_test.dart|blank is stubbed in repository'),
        'opaque',
      );
      expect(
        d['test/mocks_test.dart|blank is stubbed in repository']!.reason,
        contains('mock'),
      );
    });

    test('mapping signals, scores and kinds', () {
      final d = byTitle(analyze());
      final direct =
          d['test/u_test.dart|blank returns true for empty string']!.mapping;
      expect(direct.kind, 'direct');
      expect(direct.signals, containsAll(<String>['call', 'import', 'title']));
      expect(direct.score, closeTo(0.9, 1e-9));
      // Name collision: the test file declares its own `blank`.
      expect(
        d.containsKey('test/other_test.dart|own blank helper'),
        isFalse,
        reason: 'file-local helper shadows the name: title only = unmapped',
      );
      // Transitive (thin wrapper) with import (relative) is indirect; without import it is unmapped.
      final tr = d['test/wrapper_import_test.dart|names of the empty kind']!;
      expect(tr.mapping.kind, 'indirect');
      expect(tr.mapping.signals, containsAll(<String>['import', 'transitive']));
      expect(tr.indirect, isTrue);
      expect(
        d.containsKey('test/wrapper_test.dart|emptyName for empty'),
        isTrue,
        reason:
            'package import + call? calls emptyName not blank: transitive+import',
      );
    });

    test('generated mocks are never mapped', () {
      final files = analyze().records.single.deltas.map((d) => d.file.path);
      expect(files.any((f) => f.endsWith('.mocks.dart')), isFalse);
    });

    test('behaviour-diff raises finding risk and is reported', () {
      final rec = analyze().records.single;
      expect(rec.hasBehaviourDiff, isTrue);
      final j = rec.toJson();
      expect((j['finding'] as Map)['blocked'], isTrue);
      expect((j['finding'] as Map)['safetyBefore'], 'safe');
      expect((j['finding'] as Map)['safetyAfter'], 'review');
    });

    test('stale util index never classifies redundant', () {
      final stale = UtilTestsIndex(
        utilVersion: '1.0.0',
        members: index.members,
      );
      File(p.join(proj, 'pubspec.lock')).writeAsStringSync(
        'packages:\n  saropa_dart_utils:\n    dependency: "direct main"\n    description:\n      name: saropa_dart_utils\n    source: hosted\n    version: "2.0.0"\n',
      );
      final r = analyzeTests(
        root: proj,
        findings: readFindings(File(findingsPath).readAsStringSync()),
        catalog: <CatalogEntry>[entry],
        index: stale,
      );
      File(p.join(proj, 'pubspec.lock')).deleteSync();
      expect(r.indexStale, isTrue);
      expect(r.total('redundant'), 0);
    });
  });

  group('tests_delta.json shape', () {
    test('record has the documented keys', () {
      final doc = analyze().toJson();
      expect(doc['schema'], 1);
      final rec = (doc['records'] as List).single as Map<String, dynamic>;
      expect(
        rec.keys,
        containsAll(<String>[
          'schema',
          'findingHash',
          'ruleId',
          'localSymbol',
          'util',
          'tests',
          'summary',
          'coverageDelta',
        ]),
      );
      expect(rec['localSymbol'], 'lib/u.dart#blank');
      expect(
        rec['util'],
        'package:saropa_dart_utils/string/string_extensions.dart#isNullOrEmpty',
      );
      final t = (rec['tests'] as List).first as Map<String, dynamic>;
      expect(
        t.keys,
        containsAll(<String>[
          'file',
          'range',
          'title',
          'mapping',
          'class',
          'cases',
          'action',
        ]),
      );
      expect(
        (t['range'] as Map).keys,
        containsAll(<String>['startLine', 'startCol', 'endLine', 'endCol']),
      );
      expect(
        (t['mapping'] as Map).keys,
        containsAll(<String>['score', 'kind', 'signals']),
      );
      expect((t['action'] as Map)['edits'], isEmpty, reason: 'report only');
      expect((rec['summary'] as Map).keys, <String>[
        'redundant',
        'upstream',
        'retarget',
        'behaviourDiff',
        'opaque',
      ]);
      for (final x in (rec['tests'] as List)) {
        expect(<String>[
          'redundant',
          'upstream-candidate',
          'retarget',
          'behaviour-diff',
          'opaque',
        ], contains((x as Map)['class']));
      }
    });
  });

  group('cli', () {
    test(
        'tests --json writes tests_delta.json, exit 1 on behaviour-diff, never touches files',
        () async {
      final before =
          File(p.join(proj, 'test', 'u_test.dart')).readAsStringSync();
      final out = p.join(tmp.path, 'out1');
      final r = await cli(<String>[
        'tests',
        proj,
        '--findings',
        findingsPath,
        '--util-index',
        _writeIndex(tmp, index),
        '--json',
        '--out',
        out,
      ]);
      expect(r.$1, 1, reason: r.$3);
      final doc = jsonDecode(r.$2) as Map<String, dynamic>;
      expect((doc['summary'] as Map)['behaviourDiff'], 1);
      expect(File(p.join(out, 'tests_delta.json')).existsSync(), isTrue);
      expect(
        File(p.join(proj, 'test', 'u_test.dart')).readAsStringSync(),
        before,
      );
    });

    test('human summary and refusal of --tests delete', () async {
      final idx = _writeIndex(tmp, index);
      final r = await cli(<String>[
        'tests',
        proj,
        '--findings',
        findingsPath,
        '--util-index',
        idx,
      ]);
      expect(r.$2, contains('BEHAVIOUR-DIFF'));
      expect(r.$2, contains('nothing is deleted'));
      final d = await cli(<String>[
        'tests',
        proj,
        '--findings',
        findingsPath,
        '--tests',
        'delete',
      ]);
      expect(d.$1, 2);
      expect(d.$3, contains('never deletes'));
    });
  });

  group('upstream pack', () {
    test('refuses without consent', () async {
      final r = await cli(<String>[
        'upstream',
        '--root',
        proj,
        '--findings',
        findingsPath,
        '--out',
        p.join(tmp.path, 'noconsent'),
      ]);
      expect(r.$1, 2);
      expect(Directory(p.join(tmp.path, 'noconsent')).existsSync(), isFalse);
    });

    test(
      'generated test file parses, follows library style, is scrubbed',
      () async {
        // Plant PII-ish and project-named upstream cases next to the legit unicode case.
        File(p.join(proj, 'test', 'pii_test.dart')).writeAsStringSync('''
import 'package:acme_app/u.dart';
import 'package:test/test.dart';

void main() {
  test('blank with an email', () => expect(blank('jos\\u00e9@example.com'), isFalse));
  test('blank with a phone', () => expect(blank('+1 (555) 123-4567 \\u00e9'), isFalse));
  test('blank acme_app project name', () => expect(blank('acme_app\\u00e9'), isFalse));
  test('blank with unicode word', () => expect(blank('na\\u00efve'), isFalse));
}
''');
        final out = p.join(tmp.path, 'pack');
        final r = await cli(<String>[
          'upstream',
          '--root',
          proj,
          '--findings',
          findingsPath,
          '--util-index',
          _writeIndex(tmp, index),
          '--out',
          out,
          '--consent',
        ]);
        File(p.join(proj, 'test', 'pii_test.dart')).deleteSync();
        expect(r.$1, 0, reason: r.$3);
        final file = File(
          p.join(
            out,
            'isNullOrEmpty',
            'test',
            'string',
            'string_nullable_extensions_test.dart',
          ),
        );
        expect(file.existsSync(), isTrue, reason: r.$2);
        final src = file.readAsStringSync();
        final res = parseString(
          content: src,
          throwIfDiagnostics: false,
          featureSet: FeatureSet.latestLanguageVersion(),
        );
        expect(res.errors, isEmpty, reason: src);
        expect(
          src,
          contains("import 'package:flutter_test/flutter_test.dart';"),
        );
        expect(src, contains("group('isNullOrEmpty'"));
        final titles = RegExp("test\\(\\s*['\"](.*?)['\"],")
            .allMatches(src)
            .map((m) => m.group(1)!)
            .toList();
        expect(titles, isNotEmpty);
        for (final t in titles) {
          expect(t, startsWith('should '));
        }
        expect(titles.toSet().length, titles.length, reason: 'unique titles');
        expect(src, contains('isNullOrEmpty'));
        expect(src, contains('café'));
        expect(src, contains('naïve'));
        for (final bad in <String>['example.com', '555', 'acme', 'jane']) {
          expect(src.toLowerCase(), isNot(contains(bad)));
        }
        final issue =
            File(p.join(out, 'isNullOrEmpty', 'ISSUE.md')).readAsStringSync();
        expect(
          issue,
          contains('# Add test coverage: isNullOrEmpty for unicode'),
        );
        expect(issue, contains('gh issue create'));
        for (final f in Directory(
          out,
        ).listSync(recursive: true).whereType<File>()) {
          final t = f.readAsStringSync().toLowerCase();
          expect(t, isNot(contains('acme')), reason: f.path);
          expect(t, isNot(contains(tmp.path.toLowerCase())), reason: f.path);
        }
      },
    );

    test('scrubber heuristics', () {
      final s = Scrubber(<String>['acme_app']);
      expect(s.isPii("'a@b.co'"), isTrue);
      expect(s.isPii("'https://x.y'"), isTrue);
      expect(s.isPii("'123456789'"), isTrue);
      expect(s.isPii("'ACME_APP'"), isTrue);
      expect(s.isPii("'/home/bob/file'"), isTrue);
      expect(s.isPii("'café'"), isFalse);
    });
  });

  group('duplicate tests (profile tests)', () {
    test(
        'five data-only variants -> one finding; 3 variants, differing matchers and mock-verify -> none',
        () async {
      final fs = await findDuplicateTests(proj);
      expect(fs, hasLength(1), reason: fs.map((f) => f.message).join('\n'));
      final f = fs.single;
      expect(f.kind, 'near-duplicate');
      expect(f.ruleId, 'tests.table-driven');
      expect(f.severity, 'info');
      expect(f.fix!.safety, 'review');
      expect(f.related, hasLength(4));
      expect(f.message, contains('5 tests'));
      expect(f.message, contains('test count unchanged'));
    });

    test('applied table keeps the test count and parses', () async {
      final f = (await findDuplicateTests(proj)).single;
      var src = File(p.join(proj, f.file)).readAsStringSync();
      final lines = src.split('\n');
      // Apply edits bottom-up on lines (ranges are whole-line for these fixtures).
      final edits = f.fix!.edits.toList()
        ..sort((a, b) => b.range.startLine.compareTo(a.range.startLine));
      for (final e in edits) {
        expect(e.range.startCol, 1);
        final start = e.range.startLine - 1;
        final end = e.range.endLine - 1; // exclusive (endCol 1 of next line)
        expect(e.range.endCol, 1);
        lines.replaceRange(
          start,
          end,
          e.newText.isEmpty ? <String>[] : e.newText.trimRight().split('\n'),
        );
      }
      src = lines.join('\n');
      final res = parseString(
        content: src,
        throwIfDiagnostics: false,
        featureSet: FeatureSet.latestLanguageVersion(),
      );
      expect(res.errors, isEmpty, reason: src);
      expect(src, contains('for (final (name, v1) in <(String, String)>['));
      expect(src, contains("('a', 'a'),"));
      expect(src, contains('test(name, () => expect(blank(v1), isFalse));'));
      final parsed = parseTestFile('d_test.dart', src)!;
      expect(
        parsed.tests.where((t) => t.groups.contains('five variants')),
        hasLength(1),
        reason: 'one loop test statement replaces five',
      );
    });

    test('tests --duplicates is info only and exits 0', () async {
      final r = await cli(<String>['tests', proj, '--duplicates']);
      expect(r.$1, 0, reason: r.$3);
      expect(r.$2, contains('duplicate-test cluster'));
    });
  });
}

String _writeIndex(Directory tmp, UtilTestsIndex idx) {
  final f = File(p.join(tmp.path, 'util_idx.json'))
    ..writeAsStringSync(jsonEncode(idx.toJson()));
  return f.path;
}
