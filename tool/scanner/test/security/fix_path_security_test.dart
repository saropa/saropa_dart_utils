import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/config.dart';
import 'package:saropa_scan/src/fix/fix_runner.dart';
import 'package:saropa_scan/src/fix/journal.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  late Directory outside;
  setUp(() {
    final Directory base = Directory.systemTemp.createTempSync('sec_fix_');
    root = Directory(p.join(base.path, 'proj'))..createSync();
    outside = Directory(p.join(base.path, 'outside'))..createSync();
  });
  tearDown(() => root.parent.deleteSync(recursive: true));

  Map<String, dynamic> finding(
    String rel,
    String text,
    String needle,
    String repl,
  ) {
    final int off = text.indexOf(needle);
    final Map<String, int> r = <String, int>{
      'startLine': 1,
      'startCol': off + 1,
      'endLine': 1,
      'endCol': off + needle.length + 1,
    };
    return <String, dynamic>{
      'kind': 'replaceable',
      'ruleId': 'r',
      'file': rel,
      'range': r,
      'snippet': needle,
      'fix': <String, dynamic>{
        'safety': 'safe',
        'edits': <Map<String, dynamic>>[
          <String, dynamic>{'file': rel, 'range': r, 'newText': repl},
        ],
      },
    };
  }

  group('symlink escape on fix (F1)', () {
    test(
      'file symlink to outside file is refused and target untouched',
      () async {
        final File victim = File(p.join(outside.path, 'victim.dart'))
          ..writeAsStringSync('var a = foo;\n');
        Directory(p.join(root.path, 'lib')).createSync();
        Link(p.join(root.path, 'lib', 'x.dart')).createSync(victim.path);
        final FixResult res = await FixRunner().run(
          root: root.path,
          findings: <Map<String, dynamic>>[
            finding('lib/x.dart', 'var a = foo;\n', 'foo', 'bar'),
          ],
        );
        expect(victim.readAsStringSync(), 'var a = foo;\n');
        expect(res.changedFiles, isEmpty);
        expect(res.skipped.single.reason, contains('unsafe path'));
      },
    );

    test('directory symlink in the path is refused', () async {
      final File victim = File(p.join(outside.path, 'v.dart'))
        ..writeAsStringSync('var a = foo;\n');
      Link(p.join(root.path, 'lib')).createSync(outside.path);
      final FixResult res = await FixRunner().run(
        root: root.path,
        findings: <Map<String, dynamic>>[
          finding('lib/v.dart', 'var a = foo;\n', 'foo', 'bar'),
        ],
      );
      expect(victim.readAsStringSync(), 'var a = foo;\n');
      expect(res.skipped.single.reason, contains('unsafe path'));
    });

    test('.. and absolute outside paths are refused', () async {
      File(p.join(outside.path, 'v.dart')).writeAsStringSync('var a = foo;\n');
      for (final String f in <String>[
        '../outside/v.dart',
        p.join(outside.path, 'v.dart'),
      ]) {
        final FixResult res = await FixRunner().run(
          root: root.path,
          findings: <Map<String, dynamic>>[
            finding(f, 'var a = foo;\n', 'foo', 'bar'),
          ],
        );
        expect(res.changedFiles, isEmpty, reason: f);
      }
      expect(
        File(p.join(outside.path, 'v.dart')).readAsStringSync(),
        'var a = foo;\n',
      );
    });

    test('atomicWrite never writes through a destination symlink', () {
      final File victim = File(p.join(outside.path, 'v.txt'))
        ..writeAsStringSync('orig');
      final String link = p.join(root.path, 'l.txt');
      Link(link).createSync(victim.path);
      expect(
        () => atomicWrite(link, utf8.encode('pwn')),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        () => atomicWrite(link, utf8.encode('pwn'), root: root.path),
        throwsA(isA<FileSystemException>()),
      );
      expect(victim.readAsStringSync(), 'orig');
    });

    test('pre-seeded .saropa_tmp symlink does not redirect the write', () {
      final File victim = File(p.join(outside.path, 'v.txt'))
        ..writeAsStringSync('orig');
      final File dest = File(p.join(root.path, 'a.txt'))
        ..writeAsStringSync('old');
      Link('${dest.path}.saropa_tmp').createSync(victim.path);
      atomicWrite(dest.path, utf8.encode('new'), root: root.path);
      expect(dest.readAsStringSync(), 'new');
      expect(victim.readAsStringSync(), 'orig');
    });

    test('journal dir symlink planted in the repo is refused', () {
      Link(p.join(root.path, '.saropa', 'scan'))
          .createSync(outside.path, recursive: true);
      expect(
        () => writeJournal(
          root.path,
          <String, List<int>>{
            'a': <int>[1],
          },
          <String, List<int>>{
            'a': <int>[2],
          },
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(outside.listSync(), isEmpty);
    });
  });

  group('hostile undo manifest (F2)', () {
    late File victim;
    late Directory run;
    setUp(() {
      victim = File(p.join(outside.path, 'victim'))
        ..writeAsStringSync('precious');
      run = Directory(
        p.join(root.path, '.saropa', 'scan', 'undo', '20240101T000000000'),
      )..createSync(recursive: true);
    });

    void manifest(Map<String, dynamic> entry) {
      File(p.join(run.path, 'manifest.json')).writeAsStringSync(
        jsonEncode(<String, dynamic>{
          'runId': '20240101T000000000',
          'undone': false,
          'files': <Map<String, dynamic>>[entry],
        }),
      );
    }

    for (final Map<String, dynamic> e in <Map<String, dynamic>>[
      <String, dynamic>{'path': '../outside/victim', 'backup': 'files/0.bak'},
      <String, dynamic>{
        'path': 'a.txt',
        'backup': '../../../../outside/victim',
      },
      <String, dynamic>{'path': '/etc/passwd', 'backup': 'files/0.bak'},
      <String, dynamic>{'path': r'C:\Windows\x', 'backup': 'files/0.bak'},
      <String, dynamic>{'path': r'..\outside\victim', 'backup': 'files/0.bak'},
      <String, dynamic>{
        'path': 'ok/../../outside/victim',
        'backup': 'files/0.bak',
      },
      <String, dynamic>{'path': 5, 'backup': 'files/0.bak'},
    ]) {
      test('refused: $e', () {
        File(p.join(run.path, 'files', '0.bak')).createSync(recursive: true);
        File(p.join(run.path, 'files', '0.bak')).writeAsStringSync('EVIL');
        manifest(<String, dynamic>{
          ...e,
          'beforeHash': fnv64(utf8.encode('EVIL')),
          'afterHash': 'x',
        });
        expect(() => restoreJournal(root.path, force: true), throwsStateError);
        expect(victim.readAsStringSync(), 'precious');
      });
    }

    test('manifest entry whose path goes through a symlink is refused', () {
      Link(p.join(root.path, 'lnk')).createSync(outside.path);
      File(p.join(run.path, 'files', '0.bak'))
        ..createSync(recursive: true)
        ..writeAsStringSync('EVIL');
      manifest(<String, dynamic>{
        'path': 'lnk/victim',
        'backup': 'files/0.bak',
        'beforeHash': fnv64(utf8.encode('EVIL')),
        'afterHash': 'x',
      });
      expect(() => restoreJournal(root.path, force: true), throwsStateError);
      expect(victim.readAsStringSync(), 'precious');
    });

    test('runId traversal is refused', () {
      expect(() => restoreJournal(root.path, runId: '../..'), throwsStateError);
    });

    test('tampered backup (hash mismatch) is refused', () {
      File(p.join(root.path, 'a.txt')).writeAsStringSync('after');
      File(p.join(run.path, 'files', '0.bak'))
        ..createSync(recursive: true)
        ..writeAsStringSync('TAMPERED');
      manifest(<String, dynamic>{
        'path': 'a.txt',
        'backup': 'files/0.bak',
        'beforeHash': fnv64(utf8.encode('orig')),
        'afterHash': fnv64(utf8.encode('after')),
      });
      expect(() => restoreJournal(root.path), throwsStateError);
      expect(File(p.join(root.path, 'a.txt')).readAsStringSync(), 'after');
    });

    test('legit round trip still works', () {
      File(p.join(root.path, 'a.txt')).writeAsStringSync('after');
      final String id = writeJournal(
        root.path,
        <String, List<int>>{'a.txt': utf8.encode('orig')},
        <String, List<int>>{'a.txt': utf8.encode('after')},
      );
      restoreJournal(root.path, runId: id);
      expect(File(p.join(root.path, 'a.txt')).readAsStringSync(), 'orig');
    });
  });

  group('glob / config DoS (F4/F5)', () {
    test('repeated ** segments are linear', () {
      final String glob = '${List<String>.filled(40, '**').join('/')}/x';
      final String path = '${List<String>.filled(300, 'a').join('/')}/y';
      final Stopwatch sw = Stopwatch()..start();
      expect(globToRegExp(glob).hasMatch(path), isFalse);
      expect(matchesAny(path, <String>[glob]), isFalse);
      expect(sw.elapsedMilliseconds, lessThan(1500));
    });
    test('many interleaved wildcards do not backtrack', () {
      final String glob = '${List<String>.filled(30, '*a').join()}*b';
      final String path = 'a' * 3000;
      final Stopwatch sw = Stopwatch()..start();
      expect(globToRegExp(glob).hasMatch(path), isFalse);
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });
    test('over-long glob never matches', () {
      expect(
        globToRegExp('a' * (maxGlobLength + 1))
            .hasMatch('a' * (maxGlobLength + 1)),
        isFalse,
      );
    });
    test('glob semantics preserved', () {
      expect(
        globToRegExp('**/generated/**').hasMatch('lib/generated/x/y.dart'),
        isTrue,
      );
      expect(
        globToRegExp('**/generated/**').hasMatch('generated/y.dart'),
        isTrue,
      );
      expect(globToRegExp('lib/*.dart').hasMatch('lib/a.dart'), isTrue);
      expect(globToRegExp('lib/*.dart').hasMatch('lib/a/b.dart'), isFalse);
      expect(globToRegExp('a?c').hasMatch('abc'), isTrue);
      expect(globToRegExp('a?c').hasMatch('a/c'), isFalse);
      expect(globToRegExp('**/*.g.dart').hasMatch('x/y/z.g.dart'), isTrue);
      expect(globToRegExp('a.b').hasMatch('axb'), isFalse);
    });
    test('YAML alias bomb and oversize configs are ignored', () {
      File(
        p.join(root.path, configFileName),
      ).writeAsStringSync('a: &a [x,x,x]\nb: &b [*a,*a,*a]\nexclude: [*b]\n');
      expect(ScanConfig.load(root.path).exclude, ScanConfig().exclude);
      File(p.join(root.path, configFileName))
          .writeAsStringSync('ignore: [${'a,' * (maxConfigBytes ~/ 2)}]\n');
      expect(ScanConfig.load(root.path).ignoreRules, isEmpty);
    });
  });
}
