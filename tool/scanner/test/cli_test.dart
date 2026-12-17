@Tags(['slow', 'exec'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

late Directory proj;

Future<(int, String, String)> cli(List<String> args) async {
  final o = StringBuffer();
  final e = StringBuffer();
  final code = await runCli(args, out: o, err: e);
  return (code, o.toString(), e.toString());
}

void main() {
  setUp(() {
    proj = Directory.systemTemp.createTempSync('scanproj');
    File(p.join(proj.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
    Directory(p.join(proj.path, 'lib')).createSync();
    for (final n in ['a.dart', 'b.dart', 'clean.dart']) {
      File('test/fixtures/sample/lib/$n').copySync(p.join(proj.path, 'lib', n));
    }
  });
  tearDown(() => proj.deleteSync(recursive: true));

  test('exit codes: 1 with findings, 0 when clean, 2 on bad path', () async {
    expect((await cli(['scan', proj.path, '--no-log'])).$1, 1);
    expect(
      (await cli(['scan', p.join(proj.path, 'lib', 'clean.dart'), '--no-log']))
          .$1,
      0,
    );
    expect((await cli(['scan', p.join(proj.path, 'nope'), '--no-log'])).$1, 2);
    expect((await cli(['bogus'])).$1, 2);
    expect(
      (await cli(['scan', proj.path, '--no-log', '--fail-on', 'warning'])).$1,
      0,
    );
    expect(
      (await cli(['scan', proj.path, '--no-log', '--fail-on', 'none'])).$1,
      0,
    );
  });

  test('json output has contract shape and summary', () async {
    final r = await cli(['scan', proj.path, '--format', 'json', '--no-log']);
    final doc = jsonDecode(r.$2) as Map<String, dynamic>;
    expect(doc['version'], 1);
    final fs = (doc['findings'] as List).cast<Map<String, dynamic>>();
    expect(fs, isNotEmpty);
    expect(fs.first['file'], startsWith('lib/'));
    expect((doc['summary'] as Map)['total'], fs.length);
    expect(Finding.fromJson(fs.first).ruleId, fs.first['ruleId']);
  });

  test('jsonl, sarif, md, html, text render', () async {
    final jl = (await cli(['scan', proj.path, '-f', 'jsonl', '--no-log']))
        .$2
        .trim()
        .split('\n');
    expect(
      jl.every((l) => (jsonDecode(l) as Map).containsKey('ruleId')),
      isTrue,
    );
    final sarif = jsonDecode(
      (await cli(['scan', proj.path, '-f', 'sarif', '--no-log'])).$2,
    ) as Map;
    expect(sarif['version'], '2.1.0');
    final results = ((sarif['runs'] as List).first as Map)['results'] as List;
    expect(results, isNotEmpty);
    expect(
      ((results.first as Map)['locations'] as List).first['physicalLocation']
          ['region']['startLine'],
      isA<int>(),
    );
    expect(
      (await cli(['scan', proj.path, '-f', 'md', '--no-log'])).$2,
      contains('| Rule | Count |'),
    );
    expect(
      (await cli(['scan', proj.path, '-f', 'html', '--no-log'])).$2,
      contains('<table>'),
    );
    expect(
      (await cli(['scan', proj.path, '--no-log'])).$3,
      contains('fixable'),
    );
  });

  test('project log is written', () async {
    await cli(['scan', proj.path]);
    final dir = p.join(proj.path, '.saropa', 'scan');
    final last = jsonDecode(
      File(p.join(dir, 'last_run.json')).readAsStringSync(),
    ) as Map;
    expect(last['command'], 'scan');
    expect(last['exitCode'], 1);
    expect(
      File(p.join(dir, 'run.log')).readAsStringSync(),
      contains('scan exit=1'),
    );
    expect(Directory(p.join(dir, 'history')).listSync(), hasLength(1));
    // second run appends to run.log
    await cli(['scan', proj.path]);
    expect(File(p.join(dir, 'run.log')).readAsLinesSync(), hasLength(2));
  });

  test('.saropa/scan directory is never scanned', () async {
    await cli(['scan', proj.path]);
    final r = await cli(['scan', proj.path, '-f', 'json', '--no-log']);
    expect(r.$2, isNot(contains('.saropa/scan/')));
  });

  test('config: include/exclude, severities, ignore, failOn', () async {
    File(p.join(proj.path, 'saropa_scan.yaml')).writeAsStringSync('''
exclude:
  - lib/a.dart
''');
    // The sample's b.dart only ignores the catalog id; libmatch legitimately offers lib.datetime.isSameDateOnly.
    expect(
      (await cli(['scan', proj.path, '--no-log', '--no-lib-match'])).$1,
      0,
    );
    File(p.join(proj.path, 'saropa_scan.yaml')).writeAsStringSync('''
severities:
  string.capitalize: warning
  datetime.isSameDay: off
ignore: [string.orEmpty]
failOn: warning
''');
    final r = await cli(['scan', proj.path, '-f', 'json', '--no-log']);
    final fs = ((jsonDecode(r.$2) as Map)['findings'] as List).cast<Map>();
    expect(
      fs.firstWhere((f) => f['ruleId'] == 'string.capitalize')['severity'],
      'warning',
    );
    expect(fs.any((f) => f['ruleId'] == 'datetime.isSameDay'), isFalse);
    expect(fs.any((f) => f['ruleId'] == 'string.orEmpty'), isFalse);
    expect(r.$1, 1); // a warning exists and failOn=warning
  });

  test('--min-confidence filters', () async {
    final all = (await cli(['scan', proj.path, '-f', 'jsonl', '--no-log']))
        .$2
        .trim()
        .split('\n')
        .length;
    final hi = (await cli([
      'scan',
      proj.path,
      '-f',
      'jsonl',
      '--no-log',
      '--min-confidence',
      '0.92',
    ]))
        .$2
        .trim()
        .split('\n');
    expect(hi.length, lessThan(all));
  });

  test('baseline suppresses known findings; new ones still fail', () async {
    final base = p.join(proj.path, 'base.json');
    await cli(['scan', proj.path, '--no-log', '--write-baseline', base]);
    expect(
      (await cli(['scan', proj.path, '--no-log', '--baseline', base])).$1,
      0,
    );
    // Moving code to another line keeps the fingerprint (baseline is line independent).
    final a = File(p.join(proj.path, 'lib', 'a.dart'));
    a.writeAsStringSync('\n\n${a.readAsStringSync()}');
    expect(
      (await cli(['scan', proj.path, '--no-log', '--baseline', base])).$1,
      0,
    );
    a.writeAsStringSync(
      '${a.readAsStringSync()}\nString cap2(String t) => t[0].toUpperCase() + t.substring(1);\n',
    );
    expect(
      (await cli(['scan', proj.path, '--no-log', '--baseline', base])).$1,
      1,
    );
  });

  test('--changed-since limits to git-changed files', () async {
    Future<void> git(List<String> a) async {
      final r = await Process.run('git', a, workingDirectory: proj.path);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    }

    await git(['init', '-q']);
    await git(['config', 'user.email', 't@t']);
    await git(['config', 'user.name', 't']);
    await git(['add', '.']);
    await git(['commit', '-qm', 'init']);
    expect(
      (await cli([
        'scan',
        proj.path,
        '--no-log',
        '--changed-since',
        'HEAD',
        '--no-lib-match',
      ]))
          .$1,
      0,
    );
    File(p.join(proj.path, 'lib', 'clean.dart')).writeAsStringSync(
      'String c(String s) => s[0].toUpperCase() + s.substring(1);\n',
    );
    final r = await cli([
      'scan',
      proj.path,
      '-f',
      'json',
      '--no-log',
      '--changed-since',
      'HEAD',
    ]);
    final fs = ((jsonDecode(r.$2) as Map)['findings'] as List).cast<Map>();
    expect(fs.map((f) => f['file']).toSet(), {'lib/clean.dart'});
  });

  test('--changed-since keeps non-ASCII file names', () async {
    Future<void> git(List<String> a) async {
      final r = await Process.run('git', a, workingDirectory: proj.path);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    }

    await git(['init', '-q']);
    await git(['config', 'user.email', 't@t']);
    await git(['config', 'user.name', 't']);
    await git(['add', '.']);
    await git(['commit', '-qm', 'init']);
    File(p.join(proj.path, 'lib', 'caf\u00e9.dart')).writeAsStringSync(
      'String c(String s) => s[0].toUpperCase() + s.substring(1);\n',
    );
    final r = await cli([
      'scan',
      proj.path,
      '-f',
      'json',
      '--no-log',
      '--no-lib-match',
      '--changed-since',
      'HEAD',
    ]);
    final fs = ((jsonDecode(r.$2) as Map)['findings'] as List).cast<Map>();
    expect(fs.map((f) => f['file']).toSet(), {'lib/caf\u00e9.dart'});
  });

  test('init writes a config that loads, and refuses to overwrite', () async {
    expect((await cli(['init', proj.path])).$1, 0);
    expect(ScanConfig.load(proj.path).failOn, 'info');
    expect((await cli(['init', proj.path])).$1, 2);
    expect((await cli(['init', proj.path, '--force'])).$1, 0);
  });

  test('catalog lists rules', () async {
    final r = await cli(['catalog', '--list']);
    expect(r.$1, 0);
    expect(r.$2, contains('string.capitalize'));
  });

  test('fix --dry-run then fix applies safe fixes; undo restores', () async {
    final a = File(p.join(proj.path, 'lib', 'a.dart'));
    final before = a.readAsStringSync();
    final dry = await cli(['fix', proj.path, '--dry-run']);
    expect(dry.$1, 0, reason: dry.$3);
    expect(dry.$2, contains('isSameDay'));
    expect(a.readAsStringSync(), before);
    final real = await cli(['fix', proj.path]);
    expect(real.$1, 0, reason: real.$3);
    final after = a.readAsStringSync();
    expect(after, contains('a.isSameDay(b)'));
    expect(after, contains('saropa_dart_utils')); // import added
    expect(after, contains('s[0].toUpperCase()')); // review-level fix untouched
    expect((await cli(['fix', proj.path, '--undo'])).$1, 0);
    expect(a.readAsStringSync(), before);
  });

  test('dupes subcommand runs through the WS-B runner', () async {
    final r = await cli(['dupes', proj.path, '-f', 'json']);
    expect(r.$1, anyOf(0, 1), reason: r.$3);
    expect(() => jsonDecode(r.$2), returnsNormally);
  });
}
