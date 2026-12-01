@Tags(['slow', 'exec'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/fix/fix_runner.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  group('verify-equivalence', () {
    test('refuses to run anything without --allow-exec', () async {
      final Run r = await cli(<String>[
        'verify-equivalence',
        '--original',
        "x ?? ''",
        '--replacement',
        "x == null ? '' : x",
      ]);
      expect(r.code, 2);
      expect(r.err, contains('--allow-exec'));
      expect(r.out, isEmpty);
    });

    test(
      'equivalent pair exits 0, divergent pair exits 1 with the input',
      () async {
        final Run ok = await cli(<String>[
          'verify-equivalence',
          '--allow-exec',
          '--json',
          '--original',
          "x ?? ''",
          '--replacement',
          "x == null ? '' : x",
        ]);
        expect(ok.code, 0, reason: ok.out + ok.err);
        expect(ok.json['equivalent'], isTrue);
        expect(ok.json['samples'], greaterThan(3));
        expect(ok.err, contains('warning: running a generated harness'));

        final Run bad = await cli(<String>[
          'verify-equivalence',
          '--allow-exec',
          '--original',
          'x == null || x.isEmpty',
          '--replacement',
          'x == null || x.trim().isEmpty', //
        ]);
        expect(bad.code, 1, reason: bad.out + bad.err);
        expect(bad.out, contains('DIVERGES'));
        expect(bad.out, contains('input " "'));
      },
    );

    test('custom type and samples', () async {
      final Run r = await cli(<String>[
        'verify-equivalence',
        '--allow-exec',
        '--json',
        '--type',
        'int',
        '--sample',
        '0',
        '--sample',
        '5', //
        '--original', 'x + x', '--replacement', 'x * 2',
      ]);
      expect(r.code, 0, reason: r.out + r.err);
      expect(r.json['samples'], 2);
    });

    test('hostile input never reaches the harness', () async {
      final Run stmt = await cli(<String>[
        'verify-equivalence',
        '--allow-exec',
        '--original',
        'x; Process.runSync("touch", ["/tmp/wow_pwned"])',
        '--replacement',
        'x',
      ]);
      expect(stmt.code, 2);
      expect(File('/tmp/wow_pwned').existsSync(), isFalse);
      final Run imp = await cli(<String>[
        'verify-equivalence',
        '--allow-exec',
        '--original',
        'x',
        '--replacement',
        'x',
        '--import',
        'dart:io',
      ]);
      expect(imp.code, 2);
      final Run imp2 = await cli(<String>[
        'verify-equivalence',
        '--allow-exec',
        '--original',
        'x',
        '--replacement',
        'x',
        '--import',
        'file:///tmp/evil.dart',
      ]);
      expect(imp2.code, 2);
      final Run type = await cli(<String>[
        'verify-equivalence',
        '--allow-exec',
        '--original',
        'x',
        '--replacement',
        'x',
        '--type',
        'String> x) => 1; void f(',
      ]);
      expect(type.code, 2);
    });

    test('argument errors', () async {
      expect(
        (await cli(<String>['verify-equivalence', '--allow-exec'])).code,
        2,
      );
      expect(
        (await cli(<String>[
          'verify-equivalence',
          '--allow-exec',
          '--rule',
          'no.such.rule',
        ])).code,
        2,
      );
      expect(
        (await cli(<String>[
          'verify-equivalence',
          '--allow-exec',
          '--original',
          'x',
          '--replacement',
          'x',
          '--type',
          'Weird',
        ])).code,
        2,
      );
    });

    test('a hanging harness is killed (unproven, exit 2)', () async {
      final Run r = await cli(<String>[
        'verify-equivalence',
        '--allow-exec',
        '--timeout',
        '3',
        '--type',
        'int',
        '--sample',
        '1', //
        '--original', '(() { while (true) {} })()', '--replacement', 'x',
      ]);
      expect(r.code, 2);
      expect(r.out, contains('UNPROVEN'));
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('helpers', () {
    late Directory proj;
    setUp(() {
      proj = Directory.systemTemp.createTempSync('wow_helpers');
      File(p.join(proj.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
      Directory(p.join(proj.path, 'lib')).createSync();
      File(p.join(proj.path, 'lib', 'util.dart')).writeAsStringSync('''
bool isBlank(String? s) => s == null || s.isEmpty;

String keep(String s) => s;
''');
      File(p.join(proj.path, 'lib', 'use.dart')).writeAsStringSync('''
import 'util.dart';

bool a(String? name) => isBlank(name);
bool b(String? other) {
  return isBlank(other);
}
''');
    });
    tearDown(() => proj.deleteSync(recursive: true));

    test('reports the redundant helper with contract findings', () async {
      final Run r = await cli(<String>['helpers', proj.path, '--json']);
      expect(r.code, 1);
      final List<dynamic> fs = r.json['findings'] as List<dynamic>;
      expect(fs, hasLength(1));
      final Map<String, dynamic> f = fs.single as Map<String, dynamic>;
      expect(f['kind'], 'wow:redundant-helper');
      expect(f['file'], 'lib/util.dart');
      expect((f['fix'] as Map)['safety'], 'review');
      expect(
        ((f['fix'] as Map)['edits'] as List).length,
        3,
        reason: 'delete + two call sites',
      );
      expect((r.json['summary'] as Map)['total'], 1);

      final Run txt = await cli(<String>['helpers', proj.path]);
      expect(txt.out, contains('isBlank'));
      expect(txt.code, 1);
    });

    test(
      '--output findings feed the fixer: helper deleted, callers redirected',
      () async {
        final String out = p.join(proj.path, 'findings.json');
        expect(
          (await cli(<String>['helpers', proj.path, '--output', out])).code,
          1,
        );
        final List<dynamic> findings =
            (jsonDecode(File(out).readAsStringSync())
                    as Map<String, dynamic>)['findings']
                as List<dynamic>;
        final dynamic res = await FixRunner().run(
          root: proj.path,
          findings: findings.cast<Map<String, dynamic>>(),
          maxSafety: 'review',
        );
        expect(res.appliedCount, greaterThan(0));
        final String use = File(p.join(proj.path, 'lib', 'use.dart'))
            .readAsStringSync();
        expect(use, contains('name.isNullOrEmpty'));
        expect(use, contains('other.isNullOrEmpty'));
        expect(use, isNot(contains('isBlank(')));
        expect(
          File(p.join(proj.path, 'lib', 'util.dart')).readAsStringSync(),
          isNot(contains('isBlank')),
        );
      },
    );

    test('clean project exits 0', () async {
      File(p.join(proj.path, 'lib', 'util.dart'))
          .writeAsStringSync('String keep(String s) => s;\n');
      final Run r = await cli(<String>['helpers', proj.path]);
      expect(r.code, 0);
      expect(r.out, contains('No redundant helpers'));
    });
  });
}
