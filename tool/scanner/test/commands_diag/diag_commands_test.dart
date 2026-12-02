@Tags(['slow'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

Future<(int, String, String)> cli(List<String> args) async {
  final o = StringBuffer();
  final e = StringBuffer();
  final code = await runCli(args, out: o, err: e);
  return (code, o.toString(), e.toString());
}

final String demo = p.absolute('demo');
final String demoFile = p.join(demo, 'lib', 'formatting', 'text_format.dart');

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('diag'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('explain', () {
    test('demo finding: text and json', () async {
      final r = await cli(<String>['explain', '$demoFile:7']);
      expect(r.$1, 1);
      expect(r.$2, contains('rule string.capitalize'));
      expect(r.$2, contains(r'$1 = `s`'));
      final j = jsonDecode(
        (await cli(<String>['explain', '$demoFile:7', '--json'])).$2,
      ) as Map<String, dynamic>;
      expect(j['flagged'], isTrue);
      expect(j['file'], 'lib/formatting/text_format.dart');
      final rules = (j['rules'] as List).cast<Map<String, dynamic>>();
      expect(
        rules.any(
          (x) => x['ruleId'] == 'string.capitalize' && x['survived'] == true,
        ),
        isTrue,
      );
    });

    test('unflagged line exits 0; bad input exits 2', () async {
      expect((await cli(<String>['explain', '$demoFile:1'])).$1, 0);
      expect((await cli(<String>['explain', '$demoFile:99999'])).$1, 2);
      expect(
        (await cli(<String>['explain', p.join(tmp.path, 'nope.dart:3')])).$1,
        2,
      );
      expect((await cli(<String>['explain', 'no.such.rule'])).$1, 2);
    });

    test('explain <ruleId> describes the rule', () async {
      final r = await cli(<String>['explain', 'string.capitalize']);
      expect(r.$1, 0);
      expect(r.$2, contains('saropa_scan:ignore string.capitalize'));
    });

    test('suppression shows as dropped', () async {
      File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('name: t\n');
      final f = File(p.join(tmp.path, 'a.dart'))
        ..writeAsStringSync(
          'String c(String s) => s[0].toUpperCase() + s.substring(1); // saropa_scan:ignore string.capitalize\n',
        );
      final j = jsonDecode(
        (await cli(<String>['explain', '${f.path}:1', '--json'])).$2,
      ) as Map<String, dynamic>;
      final r = (j['rules'] as List).cast<Map<String, dynamic>>().firstWhere(
            (x) => x['ruleId'] == 'string.capitalize',
          );
      expect(r['survived'], isFalse);
    });
  });

  group('why-not', () {
    late String file;
    setUp(() {
      File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('name: t\n');
      file = (File(p.join(tmp.path, 'a.dart'))
            ..writeAsStringSync(
              'String c(String s) => s[0].toUpperCase() + s.substring(2);\n',
            ))
          .path;
    });

    test('nearest miss reports the diverging token', () async {
      final r = await cli(<String>['why-not', 'string.capitalize', '$file:1']);
      expect(r.$1, 0);
      expect(r.$2, contains('% aligned'));
      expect(r.$2, contains('expected `1` but found `2`'));
      final j = jsonDecode(
        (await cli(<String>[
          'why-not',
          'string.capitalize',
          '$file:1',
          '--json',
        ]))
            .$2,
      ) as Map<String, dynamic>;
      expect(j['matches'], isFalse);
      expect(j['reason'], 'token');
      expect(j['alignedPercent'], greaterThan(50));
      expect(j['expected'], '1');
    });

    test(
        'a real match is reported as matching; unknown rule exits 2; closest rules without id',
        () async {
      final ok = (File(p.join(tmp.path, 'b.dart'))
            ..writeAsStringSync(
              'String c(String s) => s[0].toUpperCase() + s.substring(1);\n',
            ))
          .path;
      expect(
        (await cli(<String>['why-not', 'string.capitalize', '$ok:1'])).$2,
        contains('matches'),
      );
      expect((await cli(<String>['why-not', 'nope.rule', '$ok:1'])).$1, 2);
      final c = jsonDecode(
        (await cli(<String>['why-not', '$file:1', '--json'])).$2,
      ) as Map<String, dynamic>;
      expect(c['closest'], isNotEmpty);
    });
  });

  group('explain-cluster', () {
    test('aligns a demo cluster and rejects unknown ids', () async {
      const opts = <String>[
        '--min-statements',
        '3',
        '--min-occurrences',
        '2',
        '--root',
      ];
      final r = await cli(<String>[
        'explain-cluster',
        'clone-001',
        ...opts,
        demo,
        '--json',
      ]);
      expect(r.$1, 0, reason: r.$3);
      final j = jsonDecode(r.$2) as Map<String, dynamic>;
      expect(j['id'], 'clone-001');
      final ms = (j['members'] as List).cast<Map<String, dynamic>>();
      expect(ms.length, greaterThanOrEqualTo(2));
      expect(ms.first['similarity'], 1.0);
      expect(
        (await cli(<String>['explain-cluster', 'zzz', ...opts, demo])).$1,
        2,
      );
      expect((await cli(<String>['explain-cluster'])).$1, 2);
    });
  });

  group('doctor', () {
    test('demo directory', () async {
      final r = await cli(<String>['doctor', demo, '--json']);
      expect(r.$1, 0, reason: r.$3);
      final j = jsonDecode(r.$2) as Map<String, dynamic>;
      final byId = <String, dynamic>{
        for (final c in (j['checks'] as List).cast<Map<String, dynamic>>())
          c['id'] as String: c,
      };
      for (final id in <String>[
        'sdk',
        'package_config',
        'catalog',
        'config',
        'excludes',
        'low-priority',
        'cache',
        'last-run',
        'versions',
        'environment',
      ]) {
        expect(byId.containsKey(id), isTrue, reason: id);
      }
      final cfg = (byId['config']['data']['values'] as List)
          .cast<Map<String, dynamic>>();
      expect(
        cfg.firstWhere((v) => v['key'] == 'lowPriorityMode')['source'],
        'saropa_scan.yaml:9',
      );
      expect(byId['catalog']['data']['inUse'], greaterThan(0));
      expect(byId['sdk']['data']['constraint'], '>=3.5.0 <4.0.0');
      final folders = (byId['low-priority']['data']['folders'] as List)
          .cast<Map<String, dynamic>>();
      expect(
        folders.firstWhere((f) => f['folder'] == 'test')['class'],
        'low-priority',
      );
      expect(
        (await cli(<String>['doctor', demo])).$2,
        contains('[ok  ] catalog'),
      );
    });

    test('empty directory', () async {
      final r = await cli(<String>['doctor', tmp.path, '--json']);
      expect(r.$1, 0, reason: r.$3);
      final j = jsonDecode(r.$2) as Map<String, dynamic>;
      final checks = (j['checks'] as List).cast<Map<String, dynamic>>();
      expect(checks.firstWhere((c) => c['id'] == 'sdk')['status'], 'warn');
      expect(checks.firstWhere((c) => c['id'] == 'cache')['status'], 'ok');
      expect(
        (checks.firstWhere((c) => c['id'] == 'excludes')['data']
            as Map)['dartFiles'],
        0,
      );
    });

    test(
        'reports excluded files with the responsible glob, cache and lock version',
        () async {
      File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync(
        'name: t\nenvironment:\n  sdk: ^3.13.0\ndependencies:\n  flutter:\n    sdk: flutter\n',
      );
      File(p.join(tmp.path, 'pubspec.lock')).writeAsStringSync(
        'packages:\n  saropa_dart_utils:\n    dependency: "direct main"\n    source: hosted\n    version: "1.0.0"\n',
      );
      Directory(p.join(tmp.path, 'lib')).createSync();
      File(p.join(tmp.path, 'lib', 'a.g.dart'))
          .writeAsStringSync('int x = 1;\n');
      File(p.join(tmp.path, 'lib', 'b.dart')).writeAsStringSync('int y = 1;\n');
      File(p.join(tmp.path, 'saropa_scan.yaml'))
          .writeAsStringSync('minConfidence: 0.7\n');
      await cli(<String>['scan', tmp.path]); // writes .saropa_scan/
      final j = jsonDecode(
        (await cli(<String>['doctor', tmp.path, '--json'])).$2,
      ) as Map<String, dynamic>;
      final by = <String, dynamic>{
        for (final c in (j['checks'] as List).cast<Map<String, dynamic>>())
          c['id'] as String: c,
      };
      expect(
        (by['excludes']['data']['excludedByGlob'] as Map).keys,
        contains('**/*.g.dart'),
      );
      expect(by['versions']['status'], 'warn');
      expect(by['sdk']['data']['adoptionBlockers'], isEmpty);
      expect(by['last-run']['data']['command'], 'scan');
      expect(by['cache']['data']['files'], greaterThan(0));
      expect(
        (by['config']['data']['values'] as List).firstWhere(
          (v) => v['key'] == 'minConfidence',
        )['source'],
        'saropa_scan.yaml:1',
      );
    });

    test('why-skipped names the glob', () async {
      File(p.join(tmp.path, 'x.g.dart')).writeAsStringSync('int x = 1;\n');
      final r = await cli(<String>[
        'doctor',
        tmp.path,
        '--why-skipped',
        'x.g.dart',
      ]);
      expect(r.$2, contains('excluded by glob `**/*.g.dart`'));
    });

    test('missing path exits 2', () async {
      expect(
        (await cli(<String>['doctor', '--root', p.join(tmp.path, 'nope')])).$1,
        2,
      );
    });
  });
}
