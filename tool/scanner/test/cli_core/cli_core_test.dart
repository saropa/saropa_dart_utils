@Tags(['slow', 'exec'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/pipeline.dart';
import 'package:saropa_scan/src/verify/apply_verification.dart';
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
    proj = Directory.systemTemp.createTempSync('corecli');
    File(p.join(proj.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
    Directory(p.join(proj.path, 'lib')).createSync();
    for (final n in ['a.dart', 'b.dart', 'clean.dart']) {
      File('test/fixtures/sample/lib/$n').copySync(p.join(proj.path, 'lib', n));
    }
    // Normal priority so confidences are not halved.
    File(p.join(proj.path, 'saropa_scan.yaml'))
        .writeAsStringSync('lowPriorityMode: normal\n');
  });
  tearDown(() => proj.deleteSync(recursive: true));

  group('exit codes', () {
    test('0 clean, 1 findings, 2 error, none/warning gate', () async {
      expect((await cli(['scan', proj.path, '--no-log', '--all'])).$1, 1);
      expect(
        (await cli([
          'scan',
          p.join(proj.path, 'lib', 'clean.dart'),
          '--no-log',
        ]))
            .$1,
        0,
      );
      expect(
        (await cli(['scan', p.join(proj.path, 'nope'), '--no-log'])).$1,
        2,
      );
      expect(
        (await cli(['scan', proj.path, '--no-log', '--min-confidence', 'abc']))
            .$1,
        2,
      );
      expect((await cli(['scan', proj.path, '--bogus-flag'])).$1, 2);
      expect(
        (await cli([
          'scan',
          proj.path,
          '--no-log',
          '--all',
          '--fail-on',
          'none',
        ]))
            .$1,
        0,
      );
      expect((await cli(['nosuchcmd'])).$1, 2);
      expect((await cli([])).$1, 2);
    });

    test(
      'unknown command suggests the nearest one; usage goes to stderr on error',
      () async {
        final r = await cli(['scna']);
        expect(r.$1, 2);
        expect(r.$3, contains('did you mean "scan"'));
        expect(r.$2, isEmpty);
      },
    );
  });

  group('display confidence and footer', () {
    test('footer on stderr for text; stdout holds only findings', () async {
      final r = await cli(['scan', proj.path, '--no-log']);
      expect(
        r.$3,
        matches(
          RegExp(
            r'\d+ opportunit(y|ies) to use saropa_dart_utils in \d+ files? \(\d+ scanned\)',
          ),
        ),
      );
      expect(r.$3, contains('fixable'));
      expect(r.$3, contains('catalog '));
      expect(r.$2, isNot(contains('fixable.')));
    });

    test(
      'low-confidence findings hidden by default, shown with --all',
      () async {
        final all = jsonDecode(
          (await cli(['scan', proj.path, '--no-log', '--all', '-f', 'json']))
              .$2,
        ) as Map<String, dynamic>;
        final def = jsonDecode(
          (await cli(['scan', proj.path, '--no-log', '-f', 'json'])).$2,
        ) as Map<String, dynamic>;
        final allF = (all['findings'] as List).cast<Map<String, dynamic>>();
        final defF = (def['findings'] as List).cast<Map<String, dynamic>>();
        expect(
          allF.any((f) => (f['confidence'] as num) < 0.5),
          isTrue,
          reason: 'fixture should hold a low-confidence rule',
        );
        expect(defF.every((f) => (f['confidence'] as num) >= 0.5), isTrue);
        expect(defF.length, lessThan(allF.length));
        final text = await cli(['scan', proj.path, '--no-log']);
        expect(text.$3, contains('hidden low-confidence'));
        // --min-confidence is an explicit choice: no extra hiding.
        final mc = jsonDecode(
          (await cli([
            'scan',
            proj.path,
            '--no-log',
            '-f',
            'json',
            '--min-confidence',
            '0',
          ]))
              .$2,
        ) as Map<String, dynamic>;
        expect((mc['findings'] as List).length, allF.length);
      },
    );

    test('hidden findings do not fail the run', () async {
      File(p.join(proj.path, 'lib', 'a.dart')).deleteSync();
      File(p.join(proj.path, 'lib', 'b.dart')).deleteSync();
      File(p.join(proj.path, 'lib', 'lo.dart'))
          .writeAsStringSync('String f(String? v) => v ?? "";\n');
      final shown = await cli([
        'scan',
        proj.path,
        '--no-log',
        '--all',
        '-f',
        'json',
      ]);
      final doc = jsonDecode(shown.$2) as Map<String, dynamic>;
      final fs = (doc['findings'] as List).cast<Map<String, dynamic>>();
      final lowOnly =
          fs.isNotEmpty && fs.every((f) => (f['confidence'] as num) < 0.5);
      if (lowOnly) expect((await cli(['scan', proj.path, '--no-log'])).$1, 0);
    });

    test('truncateReplacement keeps two lines and a cap', () {
      final long = 'Replace with `${List.filled(5, 'line').join('\n')}` now';
      expect(truncateReplacement(long), 'Replace with `line line ...` now');
      expect(truncateReplacement('x `${'a' * 300}`').length, lessThan(130));
      expect(truncateReplacement('short `a.b()`'), 'short `a.b()`');
    });
  });

  group('--files / --files-from', () {
    test('scans only the given files', () async {
      final r = await cli([
        'scan',
        proj.path,
        '--no-log',
        '--all',
        '-f',
        'json',
        '--files',
        p.join(proj.path, 'lib', 'a.dart'),
      ]);
      final fs = (jsonDecode(r.$2) as Map<String, dynamic>)['findings'] as List;
      expect(fs.map((f) => (f as Map)['file']).toSet(), {'lib/a.dart'});
    });

    test('--files-from, empty list scans nothing (not the whole project)',
        () async {
      final list = File(p.join(proj.path, 'list.txt'))
        ..writeAsStringSync(
          '${p.join(proj.path, 'lib', 'clean.dart')}\nREADME.md\nmissing.dart\n',
        );
      final r = await cli([
        'scan',
        proj.path,
        '--no-log',
        '--files-from',
        list.path,
      ]);
      expect(r.$1, 0);
      list.writeAsStringSync('');
      final r2 = await cli([
        'scan',
        proj.path,
        '--no-log',
        '--files-from',
        list.path,
      ]);
      expect(r2.$1, 0);
      final r3 = await cli([
        'scan',
        proj.path,
        '--no-log',
        '--files',
        'does_not_exist.dart',
      ]);
      expect(r3.$1, 0);
    });

    test('files outside the project or behind symlinks are skipped', () {
      final outside = Directory.systemTemp.createTempSync('outside');
      addTearDown(() => outside.deleteSync(recursive: true));
      final f = File(p.join(outside.path, 'x.dart'))
        ..writeAsStringSync('void f() {}');
      Link(p.join(proj.path, 'lib', 'link.dart')).createSync(f.path);
      final sel = selectFiles(proj.path, [
        f.path,
        p.join(proj.path, 'lib', 'link.dart'),
        p.join(proj.path, 'lib', 'a.dart'),
      ]);
      expect(sel.paths, [p.join(proj.path, 'lib', 'a.dart')]);
      expect(sel.warnings, hasLength(2));
    });
  });

  group('--resolve', () {
    test(
        'drops findings whose receiver is provably not the rule type, keeps unknown',
        () async {
      for (final n in ['a.dart', 'b.dart']) {
        File(p.join(proj.path, 'lib', n)).deleteSync();
      }
      File(p.join(proj.path, 'lib', 'r.dart')).writeAsStringSync('''
class Fake { bool startsWith(String p) => true; String substring(int a, [int? b]) => ''; int get length => 0; }
String f(String name, String pre) => name.startsWith(pre) ? name.substring(pre.length) : name;
Object g(Fake name, String pre) => name.startsWith(pre) ? name.substring(pre.length) : name;
String h(dynamic name, String pre) => name.startsWith(pre) ? name.substring(pre.length) : name;
''');
      List<int> lines(String out) => [
            for (final f in (jsonDecode(out) as Map)['findings'] as List)
              ((f as Map)['range'] as Map)['startLine'] as int,
          ];
      final plain = await cli([
        'scan',
        proj.path,
        '--no-log',
        '--all',
        '-f',
        'json',
        '--catalog-dir',
        'assets/catalog',
      ]);
      expect(lines(plain.$2), containsAll([2, 3, 4]));
      final r = await cli([
        'scan',
        proj.path,
        '--no-log',
        '--all',
        '--resolve',
        '-f',
        'json',
        '--catalog-dir',
        'assets/catalog',
      ]);
      expect(
          lines(r.$2),
          [
            2,
            4,
          ],
          reason: 'Fake receiver (line 3) is provably not a String');
    }, timeout: const Timeout(Duration(minutes: 2)));

    test(
      'help advertises --resolve and --files, no WS- wording anywhere',
      () async {
        for (final c in ['scan', 'fix', 'dupes', 'catalog']) {
          final h = await cli([c, '--help']);
          expect(h.$1, 0);
          expect(h.$2, isNot(contains('WS-')), reason: c);
        }
        final top = await cli(['--help']);
        expect(top.$2, isNot(contains('WS-')));
        final scanHelp = (await cli(['scan', '--help'])).$2;
        expect(scanHelp, contains('--resolve'));
        expect(scanHelp, contains('--files-from'));
        expect(scanHelp, contains('--all'));
      },
    );
  });

  group('dupes', () {
    String block(int i) => '''
int f$i(List<int> xs) {
  var total = 0;
  for (final x in xs) {
    if (x > 3) {
      total += x * 2;
    } else {
      total -= x;
    }
  }
  final avg = total / (xs.length + 1);
  print(avg);
  return total;
}
''';

    setUp(() {
      for (var i = 0; i < 4; i++) {
        File(p.join(proj.path, 'lib', 'dup$i.dart'))
            .writeAsStringSync(block(i));
      }
    });

    test(
      '--no-log writes nothing; filesScanned and summary are real',
      () async {
        final r = await cli([
          'dupes',
          proj.path,
          '--no-log',
          '-f',
          'json',
          '--min-statements',
          '3',
          '--min-occurrences',
          '2',
        ]);
        expect(
          Directory(p.join(proj.path, '.saropa', 'scan')).existsSync(),
          isFalse,
        );
        final doc = jsonDecode(r.$2) as Map<String, dynamic>;
        expect((doc['summary'] as Map)['filesScanned'], greaterThan(0));
        final text = await cli([
          'dupes',
          proj.path,
          '--no-log',
          '--min-statements',
          '3',
          '--min-occurrences',
          '2',
        ]);
        expect(text.$3, isNot(contains('in 0 file')));
        expect(text.$1, anyOf(0, 1));
      },
    );

    test(
      'without --no-log the log is written; help documents options',
      () async {
        await cli(['dupes', proj.path]);
        expect(
          File(p.join(proj.path, '.saropa', 'scan', 'last_run.json'))
              .existsSync(),
          isTrue,
        );
        final h = (await cli(['dupes', '--help'])).$2;
        expect(h, contains('--no-log'));
        expect(h, contains('statements'));
        expect(h, isNot(contains('WS-')));
      },
    );

    test('invalid option values exit 2', () async {
      expect(
        (await cli(['dupes', proj.path, '--similarity', '2', '--no-log'])).$1,
        2,
      );
      expect(
        (await cli(['dupes', proj.path, '--min-statements', '0', '--no-log']))
            .$1,
        2,
      );
    });
  });

  group('catalog --verify', () {
    test('refuses without --allow-exec', () async {
      final r = await cli(['catalog', '--verify']);
      expect(r.$1, 2);
      expect(r.$3, contains('--allow-exec'));
    });

    test(
      'catalog --list reports origin, version and verification summary',
      () async {
        final r = await cli(['catalog']);
        expect(r.$1, 0);
        expect(r.$2, contains('matchable rules'));
        expect(r.$2, contains('catalog '));
      },
    );
  });

  group('verification applied at load', () {
    test(
      'a safe rule marked diverged is downgraded; missing report is silent',
      () async {
        final d = Directory.systemTemp.createTempSync('vcat');
        addTearDown(() => d.deleteSync(recursive: true));
        File(p.join(d.path, 'r.json')).writeAsStringSync(
          jsonEncode({
            'entries': [
              {
                'id': 'x.empty',
                'util': 'u',
                'import': 'package:saropa_dart_utils/u.dart',
                'matcher': 'tokens',
                'pattern': r'$1.isEmpty ? 0 : 1',
                'replacement': r'$1.z()',
                'safety': 'safe',
                'confidence': 0.9,
              },
            ],
          }),
        );
        var c = await resolveCatalog(override: d.path);
        expect(c.entries.single.safety, 'safe'); // no report: skipped silently
        expect(c.verification, isNull);
        File(p.join(d.path, 'verification.json')).writeAsStringSync(
          jsonEncode({
            'version': 1,
            'rules': {
              'x.empty': {
                'verified': false,
                'status': 'diverged',
                'patterns': [],
              },
            },
          }),
        );
        c = await resolveCatalog(
          override: d.path,
          applyReport: (es, rep) => applyVerification(es, rep),
        );
        expect(c.verification, isNotNull);
        expect(c.entries.single.safety, 'review');
      },
    );
  });

  test('EPIPE: closing stdout early exits quietly', () async {
    // Large output through a pipe that is closed immediately.
    final sb = StringBuffer();
    for (var i = 0; i < 300; i++) {
      sb.writeln(
        'String c$i(String s) => s[0].toUpperCase() + s.substring(1);',
      );
    }
    File(p.join(proj.path, 'lib', 'big.dart')).writeAsStringSync(sb.toString());
    final script = p.absolute(p.join('bin', 'saropa_scan.dart'));
    final r = await Process.run('bash', [
      '-c',
      'dart "$script" scan "${proj.path}" --all --no-log --format json | head -c 0; echo "rc=\${PIPESTATUS[0]}"',
    ]);
    expect(r.stderr.toString(), isNot(contains('Unhandled')));
    expect(r.stderr.toString(), isNot(contains('Broken pipe')));
    expect(r.stdout.toString().trim(), 'rc=0');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
