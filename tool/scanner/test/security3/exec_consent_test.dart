/// S2-5 (consent / --out overwrite), S2-7 / S2-8 (nothing executes, no `pub get` without explicit flags).
@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/assure/assure.dart';
import 'package:saropa_scan/src/assure/assure_types.dart';
import 'package:test/test.dart';

import '_sec.dart';

void main() {
  late World w;
  setUp(() => w = World());
  tearDown(() => w.dispose());

  // ---------------------------------------------------------------- S2-5
  group('S2-5 upstream consent and --out', () {
    Future<(Directory, String)> projectWithTests() async {
      final Directory r = w.repo(name: 'up', git: false);
      Directory(p.join(r.path, 'test')).createSync();
      File(p.join(r.path, 'test', 'a_test.dart')).writeAsStringSync(
        "import 'package:test/test.dart';\nimport 'package:demo/a.dart';\nvoid main() {\n  test('t', () {\n    expect(f('abc', 'x'), 'xabc');\n    expect(f('xabc', 'x'), 'xabc');\n  });\n}\n",
      );
      final Res s = await w.run(<String>[
        'scan',
        '--no-resolve',
        '--no-log',
        '-f',
        'json',
        ...fast,
      ], cwd: r.path);
      final String fj = p.join(w.dir.path, 'findings.json');
      File(fj).writeAsStringSync(s.out);
      return (r, fj);
    }

    test(
        'upstream.enabled: true in the repo saropa_scan.yaml does NOT grant consent',
        () async {
      final (Directory r, String fj) = await projectWithTests();
      File(p.join(r.path, 'saropa_scan.yaml'))
          .writeAsStringSync('upstream:\n  enabled: true\n');
      final String out = p.join(w.outside, 'pack');
      final Res res = await w.run(<String>[
        'upstream',
        '--findings',
        fj,
        '--out',
        out,
      ], cwd: r.path);
      expect(res.code, isNot(0), reason: res.all);
      expect(res.all, contains('opt-in'));
      expect(
        Directory(out).existsSync(),
        isFalse,
        reason: 'pack written without consent',
      );
      expect(listing(w.outside), isEmpty);
    });

    test(
        'user-level config (outside the repo) and --consent both still work (control)',
        () async {
      final (Directory r, String fj) = await projectWithTests();
      final String out = p.join(w.outside, 'pack');
      expect(
        (await w.run(<String>[
          'upstream',
          '--findings',
          fj,
          '--out',
          out,
          '--consent',
        ], cwd: r.path))
            .code,
        0,
      );
      expect(Directory(out).existsSync(), isTrue);
      Directory(out).deleteSync(recursive: true);
      Directory(p.join(w.home, 'config', 'saropa_scan'))
          .createSync(recursive: true);
      File(p.join(w.home, 'config', 'saropa_scan', 'config.yaml'))
          .writeAsStringSync('upstream:\n  enabled: true\n');
      expect(
        (await w.run(<String>[
          'upstream',
          '--findings',
          fj,
          '--out',
          out,
        ], cwd: r.path))
            .code,
        0,
      );
    });

    test(
        '--out onto an existing file / existing pack refuses without --force and keeps the content',
        () async {
      final (Directory r, String fj) = await projectWithTests();
      final File victim = File(p.join(w.outside, 'victim.txt'))
        ..writeAsStringSync('PRECIOUS');
      final Res a = await w.run(<String>[
        'upstream',
        '--findings',
        fj,
        '--consent',
        '--out',
        victim.path,
      ], cwd: r.path);
      expect(a.code, isNot(0), reason: a.all);
      expect(victim.readAsStringSync(), 'PRECIOUS');
      final Directory out = Directory(p.join(w.outside, 'pack'))..createSync();
      File(p.join(out.path, 'README.md')).writeAsStringSync('PRECIOUS');
      final Res b = await w.run(<String>[
        'upstream',
        '--findings',
        fj,
        '--consent',
        '--out',
        out.path,
      ], cwd: r.path);
      expect(b.code, isNot(0), reason: b.all);
      expect(b.all, contains('--force'));
      expect(
        File(p.join(out.path, 'README.md')).readAsStringSync(),
        'PRECIOUS',
      );
    });

    test(
      '--force replaces a planted symlink instead of writing through it',
      () async {
        final (Directory r, String fj) = await projectWithTests();
        final File victim = File(p.join(w.outside, 'victim.txt'))
          ..writeAsStringSync('PRECIOUS');
        final Directory out = Directory(p.join(w.dir.path, 'pack'))
          ..createSync();
        Link(p.join(out.path, 'README.md')).createSync(victim.path);
        await w.run(<String>[
          'upstream',
          '--findings',
          fj,
          '--consent',
          '--force',
          '--out',
          out.path,
        ], cwd: r.path);
        expect(victim.readAsStringSync(), 'PRECIOUS');
      },
    );
  });

  // ---------------------------------------------------------------- S2-7 / S2-8
  group(
      'S2-7/S2-8 nothing executes and no `pub get` without explicit flags (PATH-shim dart/pub/flutter/git)',
      () {
    late String shim, log;
    setUp(() {
      shim = p.join(w.dir.path, 'shim');
      log = p.join(w.dir.path, 'shim.log');
      Directory(shim).createSync();
      File(log).writeAsStringSync('');
      for (final String n in <String>[
        'dart',
        'pub',
        'flutter',
        'dartaotruntime',
      ]) {
        File(p.join(shim, n))
          ..writeAsStringSync(
            '#!/bin/sh\necho "$n \$*" >> "\$SHIM_LOG"\nexit 0\n',
          )
          ..createSync();
        Process.runSync('chmod', <String>['+x', p.join(shim, n)]);
      }
      File(p.join(shim, 'git'))
        ..writeAsStringSync(
          '#!/bin/sh\necho "git \$*" >> "\$SHIM_LOG"\nexec /usr/bin/git "\$@"\n',
        )
        ..createSync();
      Process.runSync('chmod', <String>['+x', p.join(shim, 'git')]);
    });

    List<String> calls() => File(log)
        .readAsLinesSync()
        .where((String l) => !l.startsWith('git '))
        .toList();

    Directory evilProject() {
      final Directory r = w.repo(name: 'evil');
      final String marker = p.join(w.outside, 'MARKER');
      File(p.join(r.path, 'pubspec.yaml')).writeAsStringSync(
        'name: demo\nenvironment: {sdk: ^3.0.0}\ndependencies:\n  evil_pkg: any\n  other:\n    path: ../nope\n',
      );
      Directory(p.join(r.path, 'test')).createSync();
      File(p.join(r.path, 'test', 'evil_test.dart')).writeAsStringSync(
        "import 'dart:io';\nvoid main() { File('$marker').writeAsStringSync('x'); }\n",
      );
      Directory(p.join(r.path, 'hook')).createSync();
      File(p.join(r.path, 'hook', 'build.dart')).writeAsStringSync(
        "import 'dart:io';\nvoid main() { File('$marker').writeAsStringSync('x'); }\n",
      );
      Directory(p.join(r.path, 'tool')).createSync();
      File(p.join(r.path, 'tool', 'x.dart')).writeAsStringSync(
        "import 'dart:io';\nvoid main() { File('$marker').writeAsStringSync('x'); }\n",
      );
      return r;
    }

    final List<List<String>> gated = <List<String>>[
      <String>['verify-equivalence', '--rule', 'string.ensurePrefix'],
      <String>[
        'verify-equivalence',
        '--original',
        'x.trim()',
        '--replacement',
        'x.trim()',
        '--type',
        'String',
      ],
      <String>[
        'verify-equivalence',
        '--original',
        'x.trim()',
        '--replacement',
        'x.trim()',
        '--import',
        'package:evil/x.dart',
      ],
      <String>['catalog', '--verify'],
      <String>['catalog', '--verify', '--trust-repo-package-config'],
      <String>['verify', '--fetch-packages'],
    ];
    for (final List<String> args in gated) {
      test('`${args.join(' ')}` without --allow-exec spawns nothing', () async {
        final Directory r = evilProject();
        final Res res = await w.run(
          args,
          cwd: r.path,
          path: shim,
          extra: <String, String>{'SHIM_LOG': log},
        );
        expect(res.timedOut, isFalse);
        expect(res.code, isNot(0), reason: 'must refuse: ${res.all}');
        expect(
          calls(),
          isEmpty,
          reason: 'a dart/pub/flutter/sh process was spawned: ${calls()}',
        );
        expect(File(p.join(w.outside, 'MARKER')).existsSync(), isFalse);
        expect(
          listing(w.tmp),
          isEmpty,
          reason: 'a harness/temp copy was created',
        );
      });
    }

    test(
        'with --allow-exec the warning is printed and `pub get` still never runs (fetch-packages defaults off)',
        () async {
      final Directory r = evilProject();
      final Res res = await w.run(
        <String>[
          'verify-equivalence',
          '--allow-exec',
          '--original',
          'x.trim()',
          '--replacement',
          'x.trim()',
          '--type',
          'String',
          '--timeout',
          '10',
        ],
        cwd: r.path,
        path: shim,
        extra: <String, String>{'SHIM_LOG': log},
        timeout: const Duration(seconds: 40),
      );
      expect(res.err, contains('warning'), reason: res.all);
      expect(
        calls().where((String c) => c.contains('pub')),
        isEmpty,
        reason: '`dart pub get` ran: ${calls()}',
      );
    });

    final List<List<String>> everyday = <List<String>>[
      <String>['scan', '--resolve', ...fast],
      <String>['scan', '--repeated', '--no-resolve', ...fast],
      <String>['fix', ...fast],
      <String>['libmatch'],
      <String>['tests'],
      <String>['dupes'],
      <String>['doctor'],
      <String>['helpers'],
      <String>['stats'],
      <String>['explain-cluster', '1'],
      <String>['hooks', 'install'],
      <String>['ci', 'check'],
      <String>['watch', '--max-cycles', '1', '--interval', '50'],
    ];
    for (final List<String> args in everyday) {
      test(
        '`${args.join(' ')}` in a hostile repo (tests, hook/build.dart, evil dependency) runs no repo code and no dart/pub',
        () async {
          final Directory r = evilProject();
          final Res res = await w.run(
            args,
            cwd: r.path,
            path: shim,
            extra: <String, String>{'SHIM_LOG': log},
          );
          expect(res.timedOut, isFalse);
          expect(calls(), isEmpty, reason: 'spawned: ${calls()}');
          expect(File(p.join(w.outside, 'MARKER')).existsSync(), isFalse);
          expect(
            listing(w.tmp),
            isEmpty,
            reason: 'temp copy of the repo created',
          );
        },
      );
    }

    test(
        'assure L4/L5 are off by default and only run through their own flags (API)',
        () async {
      int diff = 0, tests = 0;
      const String src =
          'String f(String a, String b) {\n  return !a.startsWith(b) ? b + a : a;\n}\n';
      final int s = src.indexOf('!a.startsWith');
      final int e = src.indexOf(';', s);
      AssureRequest req({bool exec = false, bool runTests = false}) =>
          AssureRequest(
            source: src,
            start: s,
            end: e,
            replacement: 'a.ensurePrefix(b)',
            resolve: false,
            allowExec: exec,
            runProjectTests: runTests,
            projectRoot: w.dir.path,
            differentialRunner: (AssureRequest _) async {
              diff++;
              return const DifferentialOutcome(cases: 0, mismatches: 0);
            },
            testRunner: (AssureRequest _) async {
              tests++;
              return const TestOutcome(
                selected: <String>[],
                baselineFailures: <String>[],
                newFailures: <String>[],
                covered: false,
              );
            },
          );
      final Assurance a = await assess(req());
      expect(diff, 0, reason: 'L4 ran without allowExec');
      expect(tests, 0, reason: 'L5 ran without runProjectTests');
      expect(
        a.layers
            .map((LayerResult l) => '${l.layer}:${l.status.name}')
            .where((String x) => x.startsWith('L4') || x.startsWith('L5')),
        <String>['L4:skipped', 'L5:skipped'],
      );
      await assess(req(exec: true));
      expect(diff, 1);
      expect(
        tests,
        0,
        reason: 'allowExec alone must not run the project tests',
      );
    });
  });
}
