/// End-to-end golden tests: run the CLI in-process against `demo/`.
///
/// Regenerate goldens with `UPDATE_GOLDEN=1 dart test test/e2e`.
/// Scanner bugs found while writing these are in KNOWN_ISSUES.md; the tests
/// that exercise them are marked `skip`.
@Tags(['slow'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

final bool updateGolden = Platform.environment['UPDATE_GOLDEN'] == '1';
final String pkgRoot = Directory.current.path;
final String demoSrc = p.join(pkgRoot, 'demo');
final String goldenDir = p.join(pkgRoot, 'test', 'e2e', 'golden');

/// File holding the KNOWN_ISSUES #1 false positive (custom class `Stack`).
const String knownBugFile = 'lib/core/containers.dart';

late Directory tmp;
int _n = 0;

Future<({int code, String out, String err})> cli(List<String> args) async {
  final o = StringBuffer();
  final e = StringBuffer();
  final code = await runCli(args, out: o, err: e);
  return (code: code, out: o.toString(), err: e.toString());
}

/// Copies demo/ into a fresh temp dir (no logs/caches). By default drops the
/// file that trips KNOWN_ISSUES #1 so goldens do not depend on that bug.
Directory copyDemo({bool includeKnownBugFile = false}) {
  final dest = Directory(p.join(tmp.path, 'demo${_n++}'))
    ..createSync(recursive: true);
  for (final f in Directory(
    demoSrc,
  ).listSync(recursive: true).whereType<File>()) {
    final rel = p.relative(f.path, from: demoSrc);
    if (rel.startsWith('.saropa/scan') || rel.startsWith('.dart_tool'))
      continue;
    if (!includeKnownBugFile && p.posix.joinAll(p.split(rel)) == knownBugFile)
      continue;
    final out = File(p.join(dest.path, rel))
      ..parent.createSync(recursive: true);
    f.copySync(out.path);
  }
  return dest;
}

Map<String, String> snapshot(Directory d) => <String, String>{
      for (final f in d.listSync(recursive: true).whereType<File>())
        if (!p.relative(f.path, from: d.path).startsWith('.saropa/scan'))
          p.relative(f.path, from: d.path): f.readAsStringSync(),
    };

/// Catalog-only scan: what `fix` can apply (fix does not run the library match).
Future<Map<String, dynamic>> scanJson(
  Directory d, [
  List<String> extra = const <String>[],
]) =>
    scanJsonLib(d, <String>['--no-lib-match', '--no-resolve', ...extra]);

/// Full scan: catalog rules plus the (default-on) library match.
Future<Map<String, dynamic>> scanJsonLib(
  Directory d, [
  List<String> extra = const <String>[],
]) async {
  final r = await cli(<String>[
    'scan',
    d.path,
    '--format',
    'json',
    '--no-log',
    '--all',
    ...extra,
  ]);
  expect(r.code, anyOf(0, 1), reason: r.err);
  return jsonDecode(r.out) as Map<String, dynamic>;
}

List<Map<String, dynamic>> findingsOf(Map<String, dynamic> doc) =>
    (doc['findings'] as List).cast<Map<String, dynamic>>();

int line(Map<String, dynamic> f) => (f['range'] as Map)['startLine'] as int;

String key(Map<String, dynamic> f) => '${f['ruleId']} ${f['file']}:${line(f)}';

/// Compact, stable projection stored in the golden file.
Map<String, dynamic> project(Map<String, dynamic> f) => <String, dynamic>{
      'ruleId': f['ruleId'],
      'file': f['file'],
      'line': line(f),
      'col': (f['range'] as Map)['startCol'],
      'severity': f['severity'],
      'confidence': f['confidence'],
      'fixSafety': (f['fix'] as Map?)?['safety'],
    };

List<Map<String, dynamic>> sorted(List<Map<String, dynamic>> fs) =>
    <Map<String, dynamic>>[...fs]..sort((a, b) {
        final c = (a['file'] as String).compareTo(b['file'] as String);
        if (c != 0) return c;
        final l = line(a).compareTo(line(b));
        return l != 0
            ? l
            : (a['ruleId'] as String).compareTo(b['ruleId'] as String);
      });

/// Compares [actual] to golden file [name], or rewrites it under UPDATE_GOLDEN=1.
void expectGolden(String name, String actual) {
  final f = File(p.join(goldenDir, name));
  if (updateGolden) {
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(actual);
    return;
  }
  expect(
    f.existsSync(),
    isTrue,
    reason: 'missing golden $name; run UPDATE_GOLDEN=1 dart test test/e2e',
  );
  expect(
    actual,
    f.readAsStringSync(),
    reason:
        'golden $name differs; inspect, then UPDATE_GOLDEN=1 dart test test/e2e',
  );
}

/// Markers: `// DEMO: <kind> ...` -> (relative file, 1-based marker line).
List<({String file, int line, String kind, String arg})> markers(Directory d) {
  final out = <({String file, int line, String kind, String arg})>[];
  final re = RegExp(r'//\s*DEMO:\s*(expect|negative|suppressed)\b\s*(\S*)');
  for (final f in d
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))) {
    final lines = f.readAsLinesSync();
    final rel = p.posix.joinAll(p.split(p.relative(f.path, from: d.path)));
    for (var i = 0; i < lines.length; i++) {
      final m = re.firstMatch(lines[i]);
      if (m != null)
        out.add((file: rel, line: i + 1, kind: m.group(1)!, arg: m.group(2)!));
    }
  }
  return out;
}

void expectParses(Directory d) {
  for (final f in d
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))) {
    final res = parseString(
      content: f.readAsStringSync(),
      throwIfDiagnostics: false,
    );
    expect(
      res.errors,
      isEmpty,
      reason:
          '${p.relative(f.path, from: d.path)} has syntax errors: ${res.errors}',
    );
  }
}

void main() {
  setUp(() => tmp = Directory.systemTemp.createTempSync('saropa_e2e'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('scan golden', () {
    test('exact ruleId+file+line set matches golden', () async {
      final d = copyDemo();
      final fs = sorted(findingsOf(await scanJsonLib(d)));
      expect(fs, isNotEmpty);
      expectGolden(
        'findings.json',
        '${const JsonEncoder.withIndent('  ').convert(fs.map(project).toList())}\n',
      );
    });

    test(
        'every DEMO expect marker yields exactly that finding on the next line, and nothing else',
        () async {
      final d = copyDemo();
      final actual = findingsOf(await scanJsonLib(d)).map(key).toSet();
      final expected = <String>{
        for (final m in markers(d).where((m) => m.kind == 'expect'))
          '${m.arg} ${m.file}:${m.line + 1}',
      };
      expect(expected.length, greaterThan(30));
      expect(
        actual.difference(expected),
        isEmpty,
        reason: 'unplanned findings',
      );
      expect(
        expected.difference(actual),
        isEmpty,
        reason: 'planted but not found',
      );
    });

    test('near-miss negatives and suppressed cases produce nothing', () async {
      final d = copyDemo();
      final fs = findingsOf(await scanJsonLib(d));
      final guarded = markers(d)
          .where((m) => m.kind == 'negative' || m.kind == 'suppressed')
          .toList();
      expect(guarded.length, greaterThanOrEqualTo(12));
      for (final m in guarded) {
        final hits = fs.where((f) {
          final r = f['range'] as Map;
          return f['file'] == m.file &&
              (r['startLine'] as int) <= m.line + 1 &&
              m.line + 1 <= (r['endLine'] as int);
        });
        expect(
          hits,
          isEmpty,
          reason:
              '${m.kind} at ${m.file}:${m.line} was flagged: ${hits.map(key)}',
        );
      }
    });

    test(
        'custom class with its own isNotEmpty/last is not flagged (typed receivers)',
        () async {
      final d = copyDemo(includeKnownBugFile: true);
      // Default scan (type check on): `--no-resolve` deliberately reports unverified candidates.
      final fs = findingsOf(await scanJsonLib(d))
          .where((f) => f['file'] == knownBugFile);
      expect(fs, isEmpty);
    });
  });

  group('suppression', () {
    test(
      'ignore comments hide findings; removing them reveals exactly those',
      () async {
        final base = copyDemo();
        final before = findingsOf(await scanJson(base)).map(key).toSet();
        final stripped = copyDemo();
        var removed = 0;
        for (final f in stripped
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))) {
          final src = f.readAsStringSync();
          final next = src.replaceAll(
            RegExp(r'//\s*saropa_scan:ignore[^\n]*'),
            '// (suppression removed)',
          );
          if (next != src) {
            removed++;
            f.writeAsStringSync(next);
          }
        }
        expect(removed, greaterThanOrEqualTo(2));
        final after = findingsOf(await scanJson(stripped)).map(key).toSet();
        expect(before.difference(after), isEmpty);
        final revealed = after.difference(before);
        // lastUser (list.lastOrNull), shout (string.orEmpty), requireName (string.orEmpty)
        expect(
          revealed.where(
            (k) =>
                k.startsWith('list.lastOrNull lib/data/user_repository.dart'),
          ),
          hasLength(1),
        );
        expect(
          revealed.where(
            (k) => k.startsWith('string.orEmpty lib/data/user_repository.dart'),
          ),
          hasLength(1),
        );
        expect(
          revealed.where(
            (k) =>
                k.startsWith('string.orEmpty lib/validation/validators.dart'),
          ),
          hasLength(1),
        );
        expect(revealed, hasLength(3));
      },
    );
  });

  group('low priority', () {
    test(
      'demo config (mode normal) reports test/example at full confidence',
      () async {
        final fs = findingsOf(await scanJson(copyDemo()));
        final low = fs.where(
          (f) =>
              (f['file'] as String).startsWith('test/') ||
              (f['file'] as String).startsWith('example/'),
        );
        expect(low, isNotEmpty);
        expect(
          low.every((f) => !(f['message'] as String).contains('low priority')),
          isTrue,
        );
      },
    );

    test(
        '--low-priority low: info severity, confidence scaled, safe fixes downgraded to review',
        () async {
      final d = copyDemo();
      final normal = <String, Map<String, dynamic>>{
        for (final f in findingsOf(await scanJson(d))) key(f): f,
      };
      final lowDoc = await scanJson(d, <String>['--low-priority', 'low']);
      final lowFs = findingsOf(lowDoc);
      expect(lowFs.length, normal.length);
      var sawDowngrade = false;
      for (final f in lowFs) {
        final n = normal[key(f)]!;
        final isLow = (f['file'] as String).startsWith('test/') ||
            (f['file'] as String).startsWith('example/');
        if (isLow) {
          expect(f['severity'], 'info');
          expect(
            f['confidence'] as num,
            closeTo((n['confidence'] as num) * 0.5, 0.011),
            reason: key(f),
          );
          expect(f['message'], contains('low priority'));
          if ((n['fix'] as Map?)?['safety'] == 'safe') {
            expect((f['fix'] as Map)['safety'], 'review', reason: key(f));
            sawDowngrade = true;
          }
        } else {
          expect(f['confidence'], n['confidence'], reason: key(f));
          expect((f['fix'] as Map?)?['safety'], (n['fix'] as Map?)?['safety']);
        }
      }
      expect(sawDowngrade, isTrue);
    });

    test('--low-priority skip drops test/ and example/ entirely', () async {
      final fs = findingsOf(
        await scanJson(copyDemo(), <String>['--low-priority', 'skip']),
      );
      expect(
        fs.where(
          (f) =>
              (f['file'] as String).startsWith('test/') ||
              (f['file'] as String).startsWith('example/'),
        ),
        isEmpty,
      );
      expect(
        fs.where((f) => (f['file'] as String).startsWith('lib/')),
        isNotEmpty,
      );
    });
  });

  group('formats', () {
    test('json parses and summary matches findings', () async {
      final doc = await scanJson(copyDemo());
      expect(doc['version'], 1);
      final fs = findingsOf(doc);
      expect((doc['summary'] as Map)['total'], fs.length);
      for (final f in fs) {
        expect(Finding.fromJson(f).ruleId, f['ruleId']);
      }
    });

    test('jsonl: one finding per line', () async {
      final d = copyDemo();
      final r = await cli(<String>[
        'scan',
        d.path,
        '-f',
        'jsonl',
        '--no-log',
        '--all',
      ]);
      final lines = r.out.trim().split('\n');
      expect(lines.length, findingsOf(await scanJsonLib(d)).length);
      for (final l in lines) {
        expect(
          (jsonDecode(l) as Map).keys,
          containsAll(<String>['ruleId', 'file', 'range']),
        );
      }
    });

    test(
      'sarif has the required 2.1.0 keys and one result per finding',
      () async {
        final d = copyDemo();
        final r = await cli(<String>[
          'scan',
          d.path,
          '-f',
          'sarif',
          '--no-log',
          '--all',
        ]);
        final doc = jsonDecode(r.out) as Map<String, dynamic>;
        expect(doc['version'], '2.1.0');
        expect(doc[r'$schema'], contains('sarif'));
        final run = (doc['runs'] as List).single as Map<String, dynamic>;
        expect(((run['tool'] as Map)['driver'] as Map)['name'], 'saropa_scan');
        final results = (run['results'] as List).cast<Map<String, dynamic>>();
        expect(results.length, findingsOf(await scanJsonLib(d)).length);
        final ruleIds =
            (((run['tool'] as Map)['driver'] as Map)['rules'] as List)
                .map((r) => (r as Map)['id'])
                .toSet();
        for (final res in results) {
          expect(ruleIds, contains(res['ruleId']));
          expect((res['message'] as Map)['text'], isNotEmpty);
          final loc = ((res['locations'] as List).single
              as Map)['physicalLocation'] as Map;
          expect((loc['artifactLocation'] as Map)['uri'], isNotEmpty);
          expect((loc['region'] as Map)['startLine'], isA<int>());
        }
      },
    );

    test('md has heading, counts and a table', () async {
      final d = copyDemo();
      final total = findingsOf(await scanJsonLib(d)).length;
      final md = (await cli(<String>[
        'scan',
        d.path,
        '-f',
        'md',
        '--no-log',
        '--all',
      ]))
          .out;
      expect(md, startsWith('# saropa_scan report'));
      expect(md, contains('Findings: **$total**'));
      expect(md, contains('| Rule | Count |'));
      expect(md, contains('string.containsIgnoreCase'));
    });

    test('html is a complete, tag-balanced document', () async {
      final d = copyDemo();
      final html = (await cli(<String>[
        'scan',
        d.path,
        '-f',
        'html',
        '--no-log',
        '--all',
      ]))
          .out;
      expect(html.toLowerCase(), startsWith('<!doctype html>'));
      expect(html, contains('</html>'));
      for (final tag in <String>[
        'html',
        'head',
        'body',
        'table',
        'script',
        'style',
      ]) {
        final open = RegExp('<$tag[ >]').allMatches(html).length;
        final close = RegExp('</$tag>').allMatches(html).length;
        expect(open, close, reason: '<$tag> unbalanced');
      }
      expect(html, contains('lib/formatting/text_format.dart'));
    });

    test('--output writes the report to a file', () async {
      final d = copyDemo();
      final out = p.join(tmp.path, 'reports', 'r.sarif');
      final r = await cli(<String>[
        'scan',
        d.path,
        '-f',
        'sarif',
        '-o',
        out,
        '--no-log',
        '--all',
      ]);
      expect(r.out, isEmpty);
      expect(jsonDecode(File(out).readAsStringSync()), isA<Map>());
    });
  });

  group('exit codes', () {
    test('0 clean, 1 findings, 2 tool error', () async {
      final d = copyDemo();
      expect((await cli(<String>['scan', d.path, '--no-log'])).code, 1);
      expect(
        (await cli(<String>['scan', d.path, '--no-log', '--fail-on', 'none']))
            .code,
        0,
      );
      // every demo finding is info, so a warning threshold passes
      expect(
        (await cli(<String>[
          'scan',
          d.path,
          '--no-log',
          '--fail-on',
          'warning',
        ]))
            .code,
        0,
      );
      expect(
        (await cli(<String>[
          'scan',
          p.join(d.path, 'lib', 'models'),
          '--no-log',
          '--min-confidence',
          '1.0',
        ]))
            .code,
        0,
      );
      expect(
        (await cli(<String>['scan', p.join(d.path, 'nope'), '--no-log'])).code,
        2,
      );
      expect((await cli(<String>['bogus'])).code, 2);
      expect((await cli(<String>[])).code, 2);
      expect((await cli(<String>['scan', d.path, '--format', 'xml'])).code, 2);
    });

    test('a configured warning severity trips --fail-on warning', () async {
      final d = copyDemo();
      File(p.join(d.path, 'saropa_scan.yaml')).writeAsStringSync(
        '${File(p.join(d.path, 'saropa_scan.yaml')).readAsStringSync()}\nseverities:\n  string.isNumeric: warning\n',
      );
      expect(
        (await cli(<String>[
          'scan',
          d.path,
          '--no-log',
          '--fail-on',
          'warning',
        ]))
            .code,
        1,
      );
    });

    test('rule ignore in config silences a rule', () async {
      final d = copyDemo();
      File(p.join(d.path, 'saropa_scan.yaml')).writeAsStringSync(
        '${File(p.join(d.path, 'saropa_scan.yaml')).readAsStringSync()}\nignore:\n  - string.isNumeric\n',
      );
      expect(
        findingsOf(await scanJson(d))
            .where((f) => f['ruleId'] == 'string.isNumeric'),
        isEmpty,
      );
    });

    test('baseline: write then re-scan is clean', () async {
      final d = copyDemo();
      final bl = p.join(tmp.path, 'baseline.json');
      await cli(<String>['scan', d.path, '--no-log', '--write-baseline', bl]);
      expect(File(bl).existsSync(), isTrue);
      expect(
        (await cli(<String>['scan', d.path, '--no-log', '--baseline', bl]))
            .code,
        0,
      );
    });
  });

  group('fix', () {
    test('--dry-run diff matches golden and changes nothing', () async {
      final d = copyDemo();
      final before = snapshot(d);
      final r = await cli(<String>['fix', d.path, '--dry-run']);
      expect(r.code, 0, reason: r.err);
      expect(snapshot(d), before);
      expect(
        Directory(p.join(d.path, '.saropa', 'scan', 'undo')).existsSync(),
        isFalse,
      );
      expectGolden('fix_dry_run_safe.diff', r.out);
    });

    test('--dry-run --safety review diff matches golden', () async {
      final d = copyDemo();
      final r = await cli(<String>[
        'fix',
        d.path,
        '--dry-run',
        '--safety',
        'review',
      ]);
      expect(r.code, 0, reason: r.err);
      expectGolden('fix_dry_run_review.diff', r.out);
    });

    test(
        'safe fix then review fix: re-scan has zero findings, every file still parses',
        () async {
      final d = copyDemo();
      final pre = findingsOf(await scanJson(d));
      final safeCount =
          pre.where((f) => (f['fix'] as Map?)?['safety'] == 'safe').length;
      expect(safeCount, greaterThan(5));

      final r1 = await cli(<String>['fix', d.path]);
      expect(r1.code, 0, reason: r1.err);
      expect(r1.out, contains('Applied $safeCount fix(es)'));
      expectParses(d);
      final mid = findingsOf(await scanJson(d));
      expect(
        mid.where((f) => (f['fix'] as Map?)?['safety'] == 'safe'),
        isEmpty,
      );
      expect(mid.length, pre.length - safeCount);

      final r2 = await cli(<String>['fix', d.path, '--safety', 'review']);
      expect(r2.code, 0, reason: r2.err);
      expect(r2.out, contains('Applied ${mid.length} fix(es)'));
      expect(r2.out, contains('0 skipped'));
      expectParses(d);
      final post = await scanJson(d);
      expect((post['summary'] as Map)['fixable'], 0);
      expect(findingsOf(post), isEmpty);
      expect(
        (await cli(<String>[
          'scan',
          d.path,
          '--no-log',
          '--no-lib-match',
          '--no-resolve',
        ]))
            .code,
        0,
      );

      // Fixed files import the util they now use.
      final text = File(p.join(d.path, 'lib', 'formatting', 'text_format.dart'))
          .readAsStringSync();
      expect(
        text,
        contains(
          "import 'package:saropa_dart_utils/string/string_analysis_extensions.dart';",
        ),
      );
      expect(text, contains('haystack.containsIgnoreCase(needle)'));
      // Negatives are untouched.
      expect(text, contains("return haystack.toLowerCase().contains(needle);"));
    });

    test(
        'fix --comment full: provenance comment text never produces findings on rescan',
        () async {
      final d = copyDemo();
      final r = await cli(<String>[
        'fix',
        d.path,
        '--safety',
        'review',
        '--comment',
        'full',
      ]);
      expect(r.code, 0, reason: r.err);
      expectParses(d);
      final commented = snapshot(d).entries.where(
            (e) =>
                e.key.endsWith('.dart') && e.value.contains('// saropa_scan:'),
          );
      expect(
        commented,
        isNotEmpty,
        reason: 'expected provenance comments to be written',
      );
      // Comments quote the replaced code (`was: ...`); that text must not be re-matched.
      final post = await scanJson(d);
      expect(
        findingsOf(post),
        isEmpty,
        reason: findingsOf(post).map(key).join(', '),
      );
      final again = await cli(<String>[
        'fix',
        d.path,
        '--safety',
        'review',
        '--comment',
        'full',
      ]);
      expect(again.out, contains('Applied 0 fix(es) in 0 file(s)'));
    });

    test('fix is idempotent: a second run is a byte-for-byte no-op', () async {
      final d = copyDemo();
      expect(
        (await cli(<String>['fix', d.path, '--safety', 'review'])).code,
        0,
      );
      final after1 = snapshot(d);
      final r = await cli(<String>['fix', d.path, '--safety', 'review']);
      expect(r.out, contains('Applied 0 fix(es) in 0 file(s)'));
      expect(snapshot(d), after1);
    });

    test('--rule limits the fix to one rule', () async {
      final d = copyDemo();
      final before = snapshot(d);
      final r = await cli(<String>[
        'fix',
        d.path,
        '--rule',
        'datetime.isSameDay',
      ]);
      expect(r.code, 0, reason: r.err);
      final changed = <String>[
        for (final e in snapshot(d).entries)
          if (before[e.key] != e.value) e.key,
      ];
      expect(
        changed.toSet(),
        <String>{
          'lib/models/user.dart',
          'lib/dates/date_helpers.dart',
          'lib/utils/local_helpers.dart',
        }.map((s) => p.joinAll(s.split('/'))).toSet(),
      );
    });

    test(
      'fix --undo restores byte-identical files (single and stacked runs)',
      () async {
        final d = copyDemo();
        final original = snapshot(d);
        final r1 = await cli(<String>['fix', d.path]);
        final id1 = RegExp(r'--run-id (\S+)').firstMatch(r1.out)!.group(1)!;
        final afterSafe = snapshot(d);
        expect(afterSafe, isNot(original));
        final r2 = await cli(<String>['fix', d.path, '--safety', 'review']);
        final id2 = RegExp(r'--run-id (\S+)').firstMatch(r2.out)!.group(1)!;
        expect(id2, isNot(id1));
        expect(snapshot(d), isNot(afterSafe));

        final u2 = await cli(<String>[
          'fix',
          d.path,
          '--undo',
          '--run-id',
          id2,
        ]);
        expect(u2.code, 0, reason: u2.err);
        expect(snapshot(d), afterSafe);
        final u1 = await cli(<String>['fix', d.path, '--undo']);
        expect(u1.code, 0, reason: u1.err);
        expect(snapshot(d), original);
      },
    );

    test('undo with nothing to undo is a tool error (2)', () async {
      final d = copyDemo();
      expect((await cli(<String>['fix', d.path, '--undo'])).code, 2);
    });

    test('bare `return cfg ?? {};` fix keeps the file parseable', () async {
      final d = Directory(p.join(tmp.path, 'mini'))
        ..createSync(recursive: true);
      File(p.join(d.path, 'pubspec.yaml')).writeAsStringSync('name: mini\n');
      Directory(p.join(d.path, 'lib')).createSync();
      File(p.join(d.path, 'lib', 'a.dart')).writeAsStringSync(
        'Map<String, int> f(Map<String, int>? c) {\n  return c ?? {};\n}\n',
      );
      final r = await cli(<String>['fix', d.path, '--safety', 'review']);
      expect(r.out, contains('Applied 1 fix(es)'));
      expectParses(d);
    });
  });

  group('dupes', () {
    test('finds the planted 3-file cluster with a sensible suggested signature',
        () async {
      final d = copyDemo();
      final r = await cli(<String>['dupes', d.path, '--format', 'json']);
      expect(r.code, 1, reason: r.err);
      final all = findingsOf(jsonDecode(r.out) as Map<String, dynamic>);
      // The demo also holds one small, genuine expression-level cluster: the
      // `a.year == b.year && ...` day/month comparison copied into
      // lib/utils/local_helpers.dart (the DEMO redundant-helper). It is not the
      // planted cluster; assert it is exactly that and nothing else.
      final fs = all
          .where(
            (f) => (f['message'] as String).startsWith('Duplicate function'),
          )
          .toList();
      final extra = all.where(
        (f) => !(f['message'] as String).startsWith('Duplicate function'),
      );
      // Defaults: 2 occurrences suffice for substantial blocks, small ones need 3: only the planted
      // function cluster is reported (the two-copy day/month expression is a small block).
      expect(extra, isEmpty, reason: '${extra.map(key)}');
      expect(fs, hasLength(3));
      final files = <String>{
        'lib/reports/report_orders.dart',
        'lib/reports/report_invoices.dart',
        'lib/reports/report_refunds.dart',
      };
      expect(fs.map((f) => f['file']).toSet(), files);
      for (final f in fs) {
        expect(f['ruleId'], 'clone.duplicate');
        expect(f['kind'], 'duplicate');
        expect(f['message'], contains('repeated 3x across 3 file(s)'));
        expect(
          f['message'],
          matches(RegExp(r'consider extracting `[a-z][A-Za-z0-9_]*`')),
        );
        final related =
            (f['related'] as List).cast<Map>().map((r) => r['file']).toSet();
        expect(related, files.difference(<String>{f['file'] as String}));
        final range = f['range'] as Map;
        expect(
          (range['endLine'] as int) - (range['startLine'] as int),
          greaterThanOrEqualTo(8),
        );
      }
      // Occurrences are the same cluster.
      expect(fs.map((f) => f['hash']).toSet(), hasLength(1));
      expectGolden(
        'dupes.json',
        '${const JsonEncoder.withIndent('  ').convert(sorted(fs).map((f) => <String, dynamic>{
              'ruleId': f['ruleId'],
              'file': f['file'],
              'range': f['range'],
              'message': f['message'],
              'related': (f['related'] as List)
                  .map((r) => <String, dynamic>{
                        'file': (r as Map)['file'],
                        'range': r['range']
                      })
                  .toList(),
            }).toList())}\n',
      );
    });

    test(
      '--min-occurrences 4 finds nothing; text/md/sarif formats run',
      () async {
        final d = copyDemo();
        expect(
          (await cli(<String>['dupes', d.path, '--min-occurrences', '4'])).code,
          0,
        );
        expect(
          (await cli(<String>['dupes', d.path, '-f', 'md'])).out,
          contains('clone.duplicate'),
        );
        final s = jsonDecode(
          (await cli(<String>['dupes', d.path, '-f', 'sarif'])).out,
        ) as Map;
        expect(s['version'], '2.1.0');
      },
    );

    test(
      'test/ and example/ are not clustered unless mode is normal-only',
      () async {
        final d = copyDemo();
        final fs = findingsOf(
          jsonDecode((await cli(<String>['dupes', d.path, '-f', 'json'])).out)
              as Map<String, dynamic>,
        );
        expect(
          fs.every((f) => (f['file'] as String).startsWith('lib/')),
          isTrue,
        );
      },
    );
  });

  group('project log', () {
    test(
        'scan and dupes create .saropa/scan/{last_run.json,run.log,history/*.json}',
        () async {
      final d = copyDemo();
      expect((await cli(<String>['scan', d.path, '-f', 'json'])).code, 1);
      final dir = Directory(p.join(d.path, '.saropa', 'scan'));
      expect(dir.existsSync(), isTrue);
      final last = jsonDecode(
        File(p.join(dir.path, 'last_run.json')).readAsStringSync(),
      );
      expect(last, isA<Map>());
      expect(File(p.join(dir.path, 'run.log')).readAsStringSync(), isNotEmpty);
      final hist = Directory(p.join(dir.path, 'history'))
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.json'))
          .toList();
      expect(hist, isNotEmpty);
      expect(jsonDecode(hist.first.readAsStringSync()), isA<Map>());

      await cli(<String>['dupes', d.path]);
      final log = File(p.join(dir.path, 'run.log')).readAsStringSync();
      expect(log, contains('scan'));
      expect(log, contains('dupes'));
    });

    test('--no-log writes nothing', () async {
      final d = copyDemo();
      await cli(<String>['scan', d.path, '--no-log']);
      expect(
          Directory(p.join(d.path, '.saropa', 'scan')).existsSync(), isFalse);
    });

    test('fix writes an undo journal under .saropa/scan/undo', () async {
      final d = copyDemo();
      await cli(<String>['fix', d.path]);
      expect(
        Directory(p.join(d.path, '.saropa', 'scan', 'undo')).listSync(),
        isNotEmpty,
      );
    });
  });
}
