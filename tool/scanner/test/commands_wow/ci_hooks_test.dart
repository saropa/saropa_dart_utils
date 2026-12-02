@Tags(['slow', 'git', 'exec'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/commands/wow_ci.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late Directory proj;
  setUp(() => proj = copyDemo());
  tearDown(() => proj.deleteSync(recursive: true));

  group('ci init', () {
    test('dry-run prints, write creates, foreign file is protected', () async {
      final Run dry = await cli(<String>[
        'ci',
        'init',
        '--root',
        proj.path,
        '--dry-run',
      ]);
      expect(dry.code, 0);
      expect(dry.out, contains('upload-sarif'));
      expect(
        dry.out,
        contains('ci check --baseline .saropa_scan/baseline.json'),
      );
      expect(dry.out, contains('dart compile exe'));
      expect(File(p.join(proj.path, '.github')).existsSync(), isFalse);

      final Run w = await cli(<String>[
        'ci',
        'init',
        '--root',
        proj.path,
        '--exe',
        'dart-run',
      ]);
      expect(w.code, 0);
      final File f = File(
        p.join(proj.path, '.github', 'workflows', 'saropa_scan.yml'),
      );
      expect(
        f.readAsStringSync(),
        contains('dart run saropa_scan scan --format sarif'),
      );
      expect(f.readAsStringSync(), isNot(contains('compile exe')));
      expect(
        (await cli(<String>['ci', 'init', '--root', proj.path])).code,
        0,
        reason: 'our own file may be refreshed',
      );

      f.writeAsStringSync('name: mine\n');
      final Run foreign = await cli(<String>[
        'ci',
        'init',
        '--root',
        proj.path,
      ]);
      expect(foreign.code, 2);
      expect(f.readAsStringSync(), 'name: mine\n');
      expect(
        (await cli(<String>['ci', 'init', '--root', proj.path, '--force']))
            .code,
        0,
      );
      expect(f.readAsStringSync(), startsWith(ciMarker));
    });

    test('tool-dir flows into pub get and compile', () {
      final String y = ciWorkflowYaml(toolDir: 'tool/scanner/');
      expect(y, contains('dart pub get --directory tool/scanner'));
      expect(y, contains('dart compile exe tool/scanner/bin/saropa_scan.dart'));
    });

    test('usage errors exit 2', () async {
      expect((await cli(<String>['ci'])).code, 2);
      expect((await cli(<String>['ci', 'bogus'])).code, 2);
    });
  });

  group('ci check', () {
    test('fails only on NEW findings; line shifts do not matter', () async {
      final String base = p.join(proj.path, 'base.json');
      expect(
        (await cli(<String>[
          'ci',
          'check',
          '--root',
          proj.path,
          '--baseline',
          base,
        ]))
            .code,
        2,
        reason: 'missing baseline',
      );

      final Run wb = await cli(<String>[
        'ci',
        'check',
        '--root',
        proj.path,
        '--write-baseline',
        base,
      ]);
      expect(wb.code, 0);
      expect(
        ((jsonDecode(File(base).readAsStringSync()) as Map)['accepted'] as Map),
        isNotEmpty,
      );

      final Run clean = await cli(<String>[
        'ci',
        'check',
        '--root',
        proj.path,
        '--baseline',
        base,
      ]);
      expect(clean.code, 0, reason: clean.out + clean.err);
      expect(clean.out, contains('0 new finding(s)'));

      // Shift every line in a file with findings: keys ignore line numbers.
      final File shifted = File(
        p.join(proj.path, 'lib', 'data', 'user_repository.dart'),
      );
      shifted.writeAsStringSync(
        '// header\n// header\n${shifted.readAsStringSync()}',
      );
      expect(
        (await cli(<String>[
          'ci',
          'check',
          '--root',
          proj.path,
          '--baseline',
          base,
        ]))
            .code,
        0,
      );

      // A genuinely new finding fails the gate and is the only one reported.
      File(p.join(proj.path, 'lib', 'extra.dart'))
          .writeAsStringSync(extraSnippet);
      final Run bad = await cli(<String>[
        'ci',
        'check',
        '--root',
        proj.path,
        '--baseline',
        base,
        '--json',
      ]);
      expect(bad.code, 1);
      expect(bad.json['new'], greaterThanOrEqualTo(1));
      expect(
        (bad.json['findings'] as List).every(
          (dynamic f) => (f as Map)['file'] == 'lib/extra.dart',
        ),
        isTrue,
      );
      final Run ann = await cli(<String>[
        'ci',
        'check',
        '--root',
        proj.path,
        '--baseline',
        base,
        '--annotations',
      ]);
      expect(ann.out, contains('::'));
      expect(ann.out, contains('file=lib/extra.dart'));
    });

    test('corrupt baseline is a tool error, not a pass', () async {
      final String base = p.join(proj.path, 'base.json');
      File(base).writeAsStringSync('{not json');
      expect(
        (await cli(<String>[
          'ci',
          'check',
          '--root',
          proj.path,
          '--baseline',
          base,
        ]))
            .code,
        2,
      );
      File(base).writeAsStringSync('[]');
      expect(
        (await cli(<String>[
          'ci',
          'check',
          '--root',
          proj.path,
          '--baseline',
          base,
        ]))
            .code,
        2,
      );
    });

    test('--files-from limits the scan', () async {
      final String base = p.join(proj.path, 'base.json');
      File(base).writeAsStringSync(
        jsonEncode(<String, dynamic>{
          'version': 1,
          'accepted': <String, int>{},
        }),
      );
      final String list = p.join(proj.path, 'files.txt');
      File(list).writeAsStringSync('lib/data/user_repository.dart\n');
      final Run only = await cli(<String>[
        'ci',
        'check',
        '--root',
        proj.path,
        '--baseline',
        base,
        '--files-from',
        list,
        '--json',
      ]);
      expect(
        (only.json['findings'] as List).every(
          (dynamic f) => (f as Map)['file'] == 'lib/data/user_repository.dart',
        ),
        isTrue,
      );
      expect(only.json['new'], greaterThan(0));
    });
  });

  group('hooks', () {
    Future<void> gitInit() async {
      final ProcessResult r = await Process.run(
          'git',
          <String>[
            'init',
            '-q',
          ],
          workingDirectory: proj.path);
      expect(r.exitCode, 0);
    }

    test(
      'install, update, foreign protection, --force backup, uninstall',
      () async {
        expect(
          (await cli(<String>['hooks', 'install', '--root', proj.path])).code,
          2,
          reason: 'not a git repo',
        );
        await gitInit();
        final File hook = File(
          p.join(proj.path, '.git', 'hooks', 'pre-commit'),
        );
        final Run i = await cli(<String>[
          'hooks',
          'install',
          '--root',
          proj.path,
        ]);
        expect(i.code, 0, reason: i.err);
        expect(
          hook.readAsStringSync(),
          contains('# saropa_scan pre-commit hook'),
        );
        expect(hook.readAsStringSync(), contains('git diff --cached'));
        expect(hook.readAsStringSync(), contains('--files-from'));
        expect(
          (await cli(<String>[
            'hooks',
            'install',
            '--root',
            proj.path,
            '--json',
          ]))
              .json['status'],
          'updated',
        );

        hook.writeAsStringSync('#!/bin/sh\necho mine\n');
        final Run foreign = await cli(<String>[
          'hooks',
          'install',
          '--root',
          proj.path,
        ]);
        expect(foreign.code, 2);
        expect(hook.readAsStringSync(), contains('mine'));
        expect(
          (await cli(<String>['hooks', 'uninstall', '--root', proj.path])).code,
          1,
        );
        expect(hook.existsSync(), isTrue);

        expect(
          (await cli(<String>[
            'hooks',
            'install',
            '--root',
            proj.path,
            '--force',
          ]))
              .code,
          0,
        );
        expect(File('${hook.path}.bak').readAsStringSync(), contains('mine'));
        expect(
          (await cli(<String>['hooks', 'uninstall', '--root', proj.path])).code,
          0,
        );
        expect(hook.existsSync(), isFalse);
        expect(
          (await cli(<String>['hooks', 'uninstall', '--root', proj.path])).code,
          0,
        );
        expect((await cli(<String>['hooks', 'frobnicate'])).code, 2);
      },
    );

    test('rejects a multi-line --command', () async {
      await gitInit();
      final Run r = await cli(<String>[
        'hooks',
        'install',
        '--root',
        proj.path,
        '--command',
        'a\nrm -rf /',
      ]);
      expect(r.code, 2);
      expect(
        File(p.join(proj.path, '.git', 'hooks', 'pre-commit')).existsSync(),
        isFalse,
      );
    });

    test('installed hook scans only staged files', () async {
      if (Platform.isWindows) return;
      await gitInit();
      final String script = p.absolute('bin', 'saropa_scan.dart');
      final Run i = await cli(<String>[
        'hooks',
        'install',
        '--root',
        proj.path,
        '--command',
        "${Platform.resolvedExecutable} run $script",
      ]);
      expect(i.code, 0);
      Future<ProcessResult> git(List<String> a) =>
          Process.run('git', a, workingDirectory: proj.path);
      Future<int> hook() async => (await Process.run(
              'sh',
              <String>[
                '.git/hooks/pre-commit',
              ],
              workingDirectory: proj.path))
          .exitCode;

      File(p.join(proj.path, 'lib', 'clean.dart'))
          .writeAsStringSync('int add(int a, int b) => a + b;\n');
      await git(<String>['add', 'lib/clean.dart']);
      expect(
        await hook(),
        0,
        reason: 'only a clean file is staged; the dirty ones are ignored',
      );
      await git(<String>['add', 'lib/data/user_repository.dart']);
      expect(
        await hook(),
        1,
        reason: 'a staged file with findings blocks the commit',
      );
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}
