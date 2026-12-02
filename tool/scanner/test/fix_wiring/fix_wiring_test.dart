@Tags(['slow', 'git', 'exec'])
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/fix/fix_runner.dart';
import 'package:saropa_scan/src/provenance/provenance.dart';
import 'package:test/test.dart';

import '../provenance/util.dart';

Future<(int, String, String)> cli(List<String> args) async {
  final StringBuffer o = StringBuffer();
  final StringBuffer e = StringBuffer();
  final int code = await runCli(args, out: o, err: e);
  return (code, o.toString(), e.toString());
}

/// A git project holding the sample fixtures (4 safe fixes, 4 different rules).
Directory project({Map<String, String> extra = const <String, String>{}}) {
  final Directory d = makeRepo(<String, String>{
    'pubspec.yaml': 'name: demo\n',
    '.gitignore': '.saropa_scan/\n',
    for (final String n in <String>['a.dart', 'b.dart'])
      'lib/$n': File('test/fixtures/sample/lib/$n').readAsStringSync(),
    ...extra,
  });
  addTearDown(() => d.deleteSync(recursive: true));
  return d;
}

String read(Directory d, String rel) =>
    File(p.join(d.path, rel)).readAsStringSync();
int commitCount(Directory d) =>
    int.parse(git(d.path, <String>['rev-list', '--count', 'HEAD']).trim());

void main() {
  group('fix wiring', () {
    test(
      'default: applies with a brief comment and prints how to undo',
      () async {
        final Directory d = project();
        final (int, String, String) r = await cli(<String>['fix', d.path]);
        expect(r.$1, 0, reason: r.$3);
        expect(r.$2, contains('Undo with: saropa_scan fix --undo'));
        expect(read(d, 'lib/a.dart'), contains('// saropa_scan: '));
        expect(commitCount(d), 1, reason: 'no git without git flags');
        expect((await cli(<String>['fix', d.path, '--undo'])).$1, 0);
        expect(read(d, 'lib/a.dart'), isNot(contains('saropa_scan: ')));
      },
    );

    test(
      '--comment off leaves no markers; --dry-run changes nothing',
      () async {
        final Directory d = project();
        final String before = read(d, 'lib/a.dart');
        final (int, String, String) dry = await cli(<String>[
          'fix',
          d.path,
          '--dry-run',
        ]);
        expect(dry.$2, contains('// saropa_scan: '));
        expect(read(d, 'lib/a.dart'), before);
        expect((await cli(<String>['fix', d.path, '--comment', 'off'])).$1, 0);
        expect(read(d, 'lib/a.dart'), isNot(contains('saropa_scan: ')));
        expect(read(d, 'lib/a.dart'), isNot(before));
      },
    );

    test('config provenance.comment is honoured, flag wins', () async {
      final Directory d = project(
        extra: <String, String>{
          'saropa_scan.yaml': 'provenance:\n  comment: off\n',
        },
      );
      await cli(<String>['fix', d.path]);
      expect(read(d, 'lib/a.dart'), isNot(contains('saropa_scan: ')));
      final Directory e = project(
        extra: <String, String>{
          'saropa_scan.yaml': 'provenance:\n  comment: off\n',
        },
      );
      await cli(<String>['fix', e.path, '--comment', 'full']);
      expect(read(e, 'lib/a.dart'), contains('saropa_scan: '));
    });

    test('--limit caps the number of applied fixes', () async {
      final Directory d = project();
      final (int, String, String) r = await cli(<String>[
        'fix',
        d.path,
        '--limit',
        '2',
        '--comment',
        'off',
      ]);
      expect(r.$2, contains('Applied 2 fix(es)'));
      expect((await cli(<String>['fix', d.path, '--limit', 'x'])).$1, 2);
    });

    test(
        'commit-per rule: N commits with trailers and notes; verify, tamper, revert',
        () async {
      final Directory d = project();
      final int base = commitCount(d);
      final String original = read(d, 'lib/a.dart') + read(d, 'lib/b.dart');
      final (int, String, String) r = await cli(<String>[
        'fix',
        d.path,
        '--commit-per',
        'rule',
        '--branch',
        'auto',
      ]);
      expect(r.$1, 0, reason: r.$3);
      expect(
        git(d.path, <String>['rev-parse', '--abbrev-ref', 'HEAD']).trim(),
        startsWith('saropa-scan/'),
      );
      final int n = commitCount(d) - base;
      expect(n, greaterThanOrEqualTo(4));
      final String log = git(d.path, <String>['log', '-$n', '--format=%B']);
      expect('Saropa-Scan-Run:'.allMatches(log).length, n);
      expect('Saropa-Scan-Manifest: sha256:'.allMatches(log).length, n);
      expect('Saropa-Scan-Rule:'.allMatches(log).length, n);
      final String notes = git(d.path, <String>[
        'notes',
        '--ref=saropa_scan',
        'list',
      ]);
      expect(notes.trim().split('\n').length, n);
      expect(r.$2, contains('saropa_scan revert --run'));

      final (int, String, String) v = await cli(<String>[
        'verify-provenance',
        '--root',
        d.path,
      ]);
      expect(v.$1, 0, reason: v.$2 + v.$3);
      expect(v.$2, contains('$n scan commit'));

      // revert one rule, then the whole run
      final String rule = git(d.path, <String>[
        'log',
        '-1',
        '--format=%(trailers:key=Saropa-Scan-Rule,valueonly)',
      ]).trim();
      final (int, String, String) one = await cli(<String>[
        'revert',
        '--root',
        d.path,
        '--rule',
        rule,
      ]);
      expect(one.$1, 0, reason: one.$3);
      expect(commitCount(d), base + n + 1);
      final String session = git(d.path, <String>[
        'log',
        '-1',
        '--skip=1',
        '--format=%(trailers:key=Saropa-Scan-Run,valueonly)',
      ]).trim();
      expect(
        (await cli(<String>['revert', '--root', d.path, '--run', session])).$1,
        0,
      );
      expect(read(d, 'lib/a.dart') + read(d, 'lib/b.dart'), original);
    });

    test('tampered history fails verify-provenance (exit 1)', () async {
      final Directory d = project();
      expect((await cli(<String>['fix', d.path, '--commit-per', 'run'])).$1, 0);
      git(d.path, <String>['reset', '-q', '--soft', 'HEAD~1']);
      File(p.join(d.path, 'lib/a.dart'))
          .writeAsStringSync('${read(d, 'lib/a.dart')}void evil() {}\n');
      git(d.path, <String>['add', 'lib/a.dart']);
      git(d.path, <String>['commit', '-q', '--no-gpg-sign', '-C', 'ORIG_HEAD']);
      final (int, String, String) v = await cli(<String>[
        'verify-provenance',
        '--root',
        d.path,
      ]);
      expect(v.$1, 1);
      expect(v.$2.toLowerCase(), contains('tampered'));
    });

    test('comments strip removes markers (and --dry-run does not)', () async {
      final Directory d = project();
      await cli(<String>['fix', d.path]);
      final String fixed = read(d, 'lib/a.dart');
      expect(
        (await cli(<String>['comments', 'strip', d.path, '--dry-run'])).$2,
        contains('would remove'),
      );
      expect(read(d, 'lib/a.dart'), fixed);
      final (int, String, String) r = await cli(<String>[
        'comments',
        'strip',
        d.path,
      ]);
      expect(r.$1, 0, reason: r.$3);
      final String stripped = read(d, 'lib/a.dart');
      expect(stripped, isNot(contains('saropa_scan: ')));
      expect(stripped, contains('isSameDay'));
    });

    test(
      'dirty tree refuses without --allow-dirty and leaves files alone',
      () async {
        final Directory d = project(
          extra: <String, String>{'README.md': 'x\n'},
        );
        File(p.join(d.path, 'README.md')).writeAsStringSync('changed\n');
        final String before = read(d, 'lib/a.dart');
        final (int, String, String) r = await cli(<String>[
          'fix',
          d.path,
          '--commit-per',
          'run',
        ]);
        expect(r.$1, 2);
        expect(r.$3.toLowerCase(), contains('dirty'));
        expect(read(d, 'lib/a.dart'), before);
        final (int, String, String) ok = await cli(<String>[
          'fix',
          d.path,
          '--commit-per',
          'run',
          '--allow-dirty',
        ]);
        expect(ok.$1, 0, reason: ok.$3);
        expect(read(d, 'lib/a.dart'), isNot(before));
        expect(
          read(d, 'README.md'),
          'changed\n',
          reason: 'unrelated change is not committed or lost',
        );
        expect(
          git(d.path, <String>['status', '--porcelain']),
          contains('README.md'),
        );
      },
    );

    test('--no-git overrides config that enables git', () async {
      final Directory d = project(
        extra: <String, String>{
          'saropa_scan.yaml': 'provenance:\n  git:\n    enabled: true\n',
        },
      );
      final int base = commitCount(d);
      expect((await cli(<String>['fix', d.path, '--no-git'])).$1, 0);
      expect(commitCount(d), base);
      git(d.path, <String>['checkout', '-q', '--', '.']);
      expect((await cli(<String>['fix', d.path])).$1, 0);
      expect(commitCount(d), base + 1, reason: 'config enables git');
    });

    test(
      'symlinked and outside-root files are skipped with a warning',
      () async {
        final Directory d = project();
        final Directory out = Directory.systemTemp.createTempSync('outside');
        addTearDown(() => out.deleteSync(recursive: true));
        const String src = "String f(String? x) => x ?? '';\n";
        File(p.join(out.path, 'o.dart')).writeAsStringSync(src);
        File(p.join(d.path, 'lib/linked.dart')).writeAsStringSync(src);
        Link(p.join(d.path, 'lib/sym.dart'))
            .createSync(p.join(out.path, 'o.dart'));
        final List<Map<String, dynamic>> fs = <Map<String, dynamic>>[
          finding('lib/sym.dart', src, "x ?? ''", 'x.orEmpty'),
          finding(
            '../${p.basename(out.path)}/o.dart',
            src,
            "x ?? ''",
            'x.orEmpty',
          ),
          finding('lib/linked.dart', src, "x ?? ''", 'x.orEmpty'),
        ];
        final List<String> warns = <String>[];
        final ProvenanceFixReport rep = await runFixWithProvenance(
          root: d.path,
          findings: fs,
          config: const ProvenanceConfig(),
          tool: kTool,
          onWarning: warns.add,
        );
        final List<SkippedFix> skipped = rep.steps.single.fix.skipped;
        expect(skipped.length, 2);
        expect(
          skipped.map((SkippedFix s) => s.reason).join(' '),
          allOf(contains('unsafe path'), contains('outside root')),
        );
        expect(File(p.join(out.path, 'o.dart')).readAsStringSync(), src);
        expect(read(d, 'lib/linked.dart'), contains('orEmpty'));
        expect(rep.applied, 1);
      },
    );
  });

  group('partial apply', () {
    test('a fix that breaks syntax rolls back only itself', () async {
      final Directory d = Directory.systemTemp.createTempSync('partial');
      addTearDown(() => d.deleteSync(recursive: true));
      const String src =
          "String f(String? x) {\n  final a = x ?? '';\n  final b = x ?? '';\n  final c = x ?? '';\n  return a + b + c;\n}\n";
      File(p.join(d.path, 'a.dart')).writeAsStringSync(src);
      final List<Map<String, dynamic>> fs = <Map<String, dynamic>>[
        finding('a.dart', src, "x ?? ''", 'x.orEmpty', from: 0),
        finding(
          'a.dart',
          src,
          "x ?? ''",
          'x.orEmpty)(((',
          from: src.indexOf("x ?? ''") + 5,
        ),
        finding(
          'a.dart',
          src,
          "x ?? ''",
          'x.orEmpty',
          from: src.indexOf("x ?? ''", src.indexOf("x ?? ''") + 5) + 3,
        ),
      ];
      final FixResult r = await FixRunner().run(root: d.path, findings: fs);
      expect(r.appliedCount, 2);
      expect(r.applied.length, 2);
      expect(r.skipped.single.reason, contains('rolled back this fix only'));
      final String out = File(p.join(d.path, 'a.dart')).readAsStringSync();
      expect('x.orEmpty'.allMatches(out).length, 2);
      expect(out, contains("x ?? ''"));
      expect(out, isNot(contains(')(((')));
    });
  });
}
