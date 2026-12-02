@Tags(['slow'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/pipeline.dart' show annotateUtilVersion;
import 'package:test/test.dart';

Future<(int, String, String)> cli(List<String> args) async {
  final o = StringBuffer(), e = StringBuffer();
  final code = await runCli(args, out: o, err: e);
  return (code, o.toString(), e.toString());
}

const String _copy = '''
String dropSuffix(String text, String suffix) {
  return text.endsWith(suffix) ? text.substring(0, text.length - suffix.length) : text;
}

List<T> uniqueBy<T, K>(Iterable<T> items, K Function(T) keyOf) {
  final Set<K> seen = <K>{};
  final List<T> result = <T>[];
  for (final T element in items) {
    final K key = keyOf(element);
    if (seen.add(key)) result.add(element);
  }
  return result;
}
''';

void main() {
  late Directory proj;
  setUp(() {
    proj = Directory.systemTemp.createTempSync('verlm');
    File(p.join(proj.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
    Directory(p.join(proj.path, 'lib')).createSync();
    File(p.join(proj.path, 'lib', 'a.dart')).writeAsStringSync(_copy);
    File(p.join(proj.path, 'saropa_scan.yaml'))
        .writeAsStringSync('lowPriorityMode: normal\n');
  });
  tearDown(() => proj.deleteSync(recursive: true));

  group('project util version detection', () {
    String lock(String body) =>
        'packages:\n  saropa_dart_utils:\n$body\nsdks:\n  dart: ">=3.0.0 <4.0.0"\n';

    test('hosted, git, path, workspace, melos, constraint, none', () {
      File(
        p.join(proj.path, 'pubspec.lock'),
      ).writeAsStringSync(lock('    source: hosted\n    version: "1.7.2"\n'));
      var i = detectProjectUtilVersion(proj.path);
      expect((i.version, i.source), ('1.7.2', 'hosted'));

      File(p.join(proj.path, 'pubspec.lock')).writeAsStringSync(
        lock(
          '    source: git\n    version: "1.9.0"\n    description:\n      url: "https://example.com/x.git"\n',
        ),
      );
      i = detectProjectUtilVersion(proj.path);
      expect((i.version, i.source), ('1.9.0', 'git'));

      final util = Directory(p.join(proj.path, 'vendor', 'utils'))
        ..createSync(recursive: true);
      File(p.join(util.path, 'pubspec.yaml'))
          .writeAsStringSync('name: saropa_dart_utils\nversion: 3.1.4+2\n');
      File(p.join(proj.path, 'pubspec.lock')).writeAsStringSync(
        lock(
          '    source: path\n    version: "0.0.1"\n    description:\n      path: vendor/utils\n      relative: true\n',
        ),
      );
      i = detectProjectUtilVersion(proj.path);
      expect(
        (i.version, i.source),
        ('3.1.4', 'path'),
      ); // the pubspec at the path wins over the stale lock

      // workspace: member without its own lock, lock at the workspace root
      final ws = Directory(p.join(proj.path, 'packages', 'app'))
        ..createSync(recursive: true);
      File(p.join(ws.path, 'pubspec.yaml'))
          .writeAsStringSync('name: app\nresolution: workspace\n');
      File(
        p.join(proj.path, 'pubspec.lock'),
      ).writeAsStringSync(lock('    source: hosted\n    version: "2.0.0"\n'));
      i = detectProjectUtilVersion(ws.path);
      expect((i.version, i.source), ('2.0.0', 'workspace'));

      // melos: path dependency recorded in pubspec_overrides.yaml, no lock
      File(p.join(proj.path, 'pubspec.lock')).deleteSync();
      File(p.join(proj.path, 'pubspec_overrides.yaml')).writeAsStringSync(
        'dependency_overrides:\n  saropa_dart_utils:\n    path: vendor/utils\n',
      );
      i = detectProjectUtilVersion(proj.path);
      expect((i.version, i.source), ('3.1.4', 'melos'));
      File(p.join(proj.path, 'pubspec_overrides.yaml')).deleteSync();

      File(p.join(proj.path, 'pubspec.yaml')).writeAsStringSync(
        'name: demo\ndependencies:\n  saropa_dart_utils: ^1.4.0\n',
      );
      i = detectProjectUtilVersion(proj.path);
      expect((i.version, i.source), ('1.4.0', 'constraint'));

      File(p.join(proj.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
      i = detectProjectUtilVersion(proj.path);
      expect((i.version, i.source), (null, 'none'));
    });

    test('compareVersions', () {
      expect(compareVersions('1.2.3', '1.10.0'), lessThan(0));
      expect(compareVersions('2.0.0', '2.0.0'), 0);
      expect(compareVersions('x', '2.0.0'), isNull);
      expect(normalizeVersion('v1.2.3+4'), '1.2.3');
    });

    test('annotateUtilVersion marks findings that need a newer util', () {
      final f = Finding(
        kind: 'replaceable',
        ruleId: 'x',
        file: 'a.dart',
        range: const Range(startLine: 1, startCol: 1, endLine: 1, endCol: 2),
        severity: 'info',
        message: 'm',
        fix: const Fix(safety: 'safe', edits: <Edit>[]),
      );
      final older = annotateUtilVersion(
        f,
        since: '1.6.2',
        project: const ProjectUtilInfo('1.5.0', 'hosted'),
      );
      expect(older.extra['needsUpgrade'], {'minVersion': '1.6.2'});
      expect(older.fix!.extra['requiresUpgrade'], isTrue);
      expect(older.severity, 'info');
      expect(older.fix, isNotNull);
      final ok = annotateUtilVersion(
        f,
        since: '1.6.2',
        project: const ProjectUtilInfo('2.0.0', 'hosted'),
      );
      expect(ok.extra.containsKey('needsUpgrade'), isFalse);
      final none = annotateUtilVersion(
        f,
        since: '1.6.2',
        project: const ProjectUtilInfo(null, 'none'),
      );
      expect(none.extra['notInstalled'], isTrue);
      expect(
        (Finding.fromJson(older.toJson()).extra['needsUpgrade']
            as Map)['minVersion'],
        '1.6.2',
      );
    });
  });

  group('scan runs library match by default', () {
    test(
      'libmatch finds the copied util; summary counts utils first',
      () async {
        final r = await cli([
          'scan',
          proj.path,
          '--no-log',
          '--format',
          'json',
        ]);
        final doc = jsonDecode(r.$2) as Map<String, dynamic>;
        final s = doc['summary'] as Map<String, dynamic>;
        expect(s['utilsOpportunities'], greaterThanOrEqualTo(2));
        expect((s['byUtil'] as Map).keys.join(), contains('distinctBy'));
        expect(s.containsKey('needsUpgrade'), isTrue);
        expect(s['repeatedCodeClusters'], 0);
        final lm = (doc['saropaDartUtils'] as Map)['libMatch'] as Map;
        expect(lm['ran'], isTrue);
        expect(lm['indexUtilVersion'], isNotNull);
        final lib = (doc['findings'] as List)
            .cast<Map>()
            .where((f) => '${f['ruleId']}'.startsWith('lib.'))
            .toList();
        expect(lib, isNotEmpty);
        expect(lib.first['libmatch'], isA<Map>());
        expect(r.$1, 1);
      },
    );

    test(
      'footer leads with utils opportunities and reports the index',
      () async {
        final r = await cli(['scan', proj.path, '--no-log']);
        expect(
          r.$3,
          matches(
            RegExp(
              r'\d+ opportunit(y|ies) to use saropa_dart_utils in \d+ files?',
            ),
          ),
        );
        expect(r.$3, contains('library match:'));
        expect(r.$3, contains('saropa_dart_utils: not a dependency'));
      },
    );

    test(
      '--no-lib-match and config libMatch:false switch it off (and say so)',
      () async {
        var r = await cli([
          'scan',
          proj.path,
          '--no-log',
          '--no-lib-match',
          '--format',
          'json',
        ]);
        var doc = jsonDecode(r.$2) as Map<String, dynamic>;
        expect(
          ((doc['saropaDartUtils'] as Map)['libMatch'] as Map)['ran'],
          isFalse,
        );
        expect(
          (doc['findings'] as List).cast<Map>().where(
                (f) => '${f['ruleId']}'.startsWith('lib.'),
              ),
          isEmpty,
        );
        File(p.join(proj.path, 'saropa_scan.yaml'))
            .writeAsStringSync('lowPriorityMode: normal\nlibMatch: false\n');
        r = await cli(['scan', proj.path, '--no-log']);
        expect(r.$3, contains('library match: off'));
      },
    );

    test('needsUpgrade appears when the project locks an older util', () async {
      File(p.join(proj.path, 'pubspec.lock')).writeAsStringSync(
        'packages:\n  saropa_dart_utils:\n    source: hosted\n    version: "1.0.0"\n',
      );
      final r = await cli(['scan', proj.path, '--no-log', '--format', 'json']);
      final doc = jsonDecode(r.$2) as Map<String, dynamic>;
      final fs = (doc['findings'] as List).cast<Map>();
      final up = fs.where((f) => f['needsUpgrade'] != null).toList();
      expect(up, isNotEmpty);
      expect(
        (up.first['needsUpgrade'] as Map)['minVersion'],
        matches(RegExp(r'^\d+\.\d+\.\d+$')),
      );
      expect((up.first['fix'] as Map?)?['requiresUpgrade'], isTrue);
      expect(up.first['severity'], 'info'); // severity unchanged
      expect((doc['summary'] as Map)['needsUpgrade'], up.length);
      expect(
        ((doc['saropaDartUtils'] as Map)['project'] as Map)['version'],
        '1.0.0',
      );
    });

    test('--repeated adds the second section; its counts sit beside the utils',
        () async {
      final big = StringBuffer();
      for (var i = 0; i < 6; i++) {
        big.writeln(
          '  total += xs.length * ${i + 2} + xs.where((x) => x > $i).length;',
        );
        big.writeln('  if (total > ${1000 + i}) total -= ${i + 1};');
      }
      for (final n in ['one', 'two']) {
        File(p.join(proj.path, 'lib', '$n.dart')).writeAsStringSync(
          'int $n(List<int> xs) {\n  var total = 0;\n$big  return total;\n}\n',
        );
      }
      final t = await cli(['scan', proj.path, '--no-log', '--repeated']);
      expect(t.$2, contains('== Opportunities to use saropa_dart_utils'));
      expect(t.$2, contains('== Repeated code worth extracting'));
      expect(t.$3, contains('repeated-code cluster'));
      final j = await cli([
        'scan',
        proj.path,
        '--no-log',
        '--dupes',
        '--format',
        'json',
      ]);
      final s = (jsonDecode(j.$2) as Map)['summary'] as Map;
      expect(s['repeatedCodeClusters'], greaterThanOrEqualTo(1));
      expect(s['utilsOpportunities'], greaterThanOrEqualTo(1));
      // Without the flag the repeated code is not part of scan.
      final plain = await cli([
        'scan',
        proj.path,
        '--no-log',
        '--format',
        'json',
      ]);
      expect(
        ((jsonDecode(plain.$2) as Map)['summary']
            as Map)['repeatedCodeClusters'],
        0,
      );
      final md = await cli([
        'scan',
        proj.path,
        '--no-log',
        '--repeated',
        '--format',
        'md',
      ]);
      expect(md.$2, contains('## Repeated code worth extracting'));
    });
  });

  group('strict verification', () {
    test(
      'strict by default; --lenient-verification and config relax it',
      () async {
        final strict = await cli([
          'scan',
          proj.path,
          '--no-log',
          '--format',
          'json',
        ]);
        final lenient = await cli([
          'scan',
          proj.path,
          '--no-log',
          '--lenient-verification',
          '--format',
          'json',
        ]);
        final a = jsonDecode(strict.$2) as Map<String, dynamic>,
            b = jsonDecode(lenient.$2) as Map<String, dynamic>;
        expect(a['strictVerification'], isTrue);
        expect(b['strictVerification'], isFalse);
        expect(
          a['safeRulesDowngradedUnverified'],
          greaterThan(b['safeRulesDowngradedUnverified'] as int),
        );
        expect(b['safeRulesDowngradedUnverified'], 0);
        final text = await cli(['scan', proj.path, '--no-log']);
        expect(
          text.$3,
          matches(RegExp(r'\d+ safe rules downgraded \(unverified\)')),
        );
        File(p.join(proj.path, 'saropa_scan.yaml')).writeAsStringSync(
          'lowPriorityMode: normal\nstrictVerification: false\n',
        );
        final cfg = await cli([
          'scan',
          proj.path,
          '--no-log',
          '--format',
          'json',
        ]);
        expect((jsonDecode(cfg.$2) as Map)['strictVerification'], isFalse);
      },
    );

    test(
        'a non-bool strictVerification is a config error; fix and libmatch accept the flag',
        () async {
      File(p.join(proj.path, 'saropa_scan.yaml'))
          .writeAsStringSync('strictVerification: maybe\n');
      expect((await cli(['scan', proj.path, '--no-log'])).$1, 2);
      File(p.join(proj.path, 'saropa_scan.yaml'))
          .writeAsStringSync('lowPriorityMode: normal\n');
      expect(
        (await cli([
          'libmatch',
          proj.path,
          '--lenient-verification',
          '--no-cache',
        ]))
            .$1,
        anyOf(0, 1),
      );
      expect(
        (await cli(['fix', proj.path, '--dry-run', '--lenient-verification']))
            .$1,
        anyOf(0, 1),
      );
      expect(
        (await cli(['catalog', '--lenient-verification'])).$2,
        contains('catalog built for saropa_dart_utils'),
      );
    });
  });

  group('help and safety', () {
    test('top-level --help lists every command, grouped', () async {
      final h = (await cli(['--help'])).$2;
      for (final g in ['Core:', 'Fix & undo:', 'Diagnostics:', 'Extras:']) {
        expect(h, contains(g));
      }
      for (final c in [
        'scan',
        'dupes',
        'libmatch',
        'doctor',
        'fix',
        'heatmap',
        'upstream',
      ]) {
        expect(h, matches(RegExp('^  $c ', multiLine: true)), reason: c);
      }
      expect(h, contains('75 another scan holds'));
    });

    test('--changed-since never lets the ref act as a git option', () async {
      final victim = File(p.join(proj.path, 'victim.txt'))
        ..writeAsStringSync('PRECIOUS');
      await cli([
        'scan',
        proj.path,
        '--no-log',
        '--changed-since',
        '--output=${victim.path}',
      ]);
      expect(victim.readAsStringSync(), 'PRECIOUS');
    });
  });

  group('doctor', () {
    test(
      '--json exposes project/catalog/libindex versions and compatibility',
      () async {
        File(p.join(proj.path, 'pubspec.lock')).writeAsStringSync(
          'packages:\n  saropa_dart_utils:\n    source: hosted\n    version: "1.0.0"\n',
        );
        final r = await cli(['doctor', '--root', proj.path, '--json']);
        final d = jsonDecode(r.$2) as Map<String, dynamic>;
        expect(d['projectUtilVersion'], '1.0.0');
        expect(d['catalogUtilVersion'], isNotNull);
        expect(d['libindexUtilVersion'], isNotNull);
        expect(d['compatible'], isFalse);
        final v = d['versions'] as Map;
        expect(v['projectUtilVersion'], '1.0.0');
        expect(v['catalogTarget'], isNotNull);
        expect(v['libindexUtilVersion'], isNotNull);
        expect(v['compatible'], isFalse);
        final li = (d['checks'] as List).cast<Map>().firstWhere(
              (c) => c['id'] == 'libindex',
            );
        expect((li['data'] as Map)['present'], isTrue);
        File(p.join(proj.path, 'pubspec.lock')).deleteSync();
        final r2 = await cli(['doctor', '--root', proj.path, '--json']);
        expect((jsonDecode(r2.$2) as Map)['compatible'], isNull);
      },
    );
  });
}
