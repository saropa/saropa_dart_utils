// CRLF / BOM / Windows-path fixtures for file-editing and reporting code.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/config_edit.dart';
import 'package:saropa_scan/src/discovery.dart';
import 'package:saropa_scan/src/fix/journal.dart';
import 'package:saropa_scan/src/fix/text_utils.dart';
import 'package:saropa_scan/src/models.dart';
import 'package:saropa_scan/src/provenance/comments.dart';
import 'package:saropa_scan/src/report/report.dart';
import 'package:saropa_scan/src/wow/precommit.dart';
import 'package:test/test.dart';

const List<int> _bom = <int>[0xEF, 0xBB, 0xBF];

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('saropa_platform_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('config_edit on CRLF files', () {
    test('add keeps CRLF everywhere and does not mix endings', () {
      final f = File(p.join(tmp.path, 'saropa_scan.yaml'))
        ..writeAsStringSync(
          '# top\r\nexclude:\r\n  - a/**\r\nmin_confidence: 0.5\r\n',
        );
      expect(addExclude(f, 'b/**'), isTrue);
      final t = f.readAsStringSync();
      expect(t.replaceAll('\r\n', ''), isNot(contains('\n')));
      expect(readExcludes(f), <String>['a/**', 'b/**']);
      expect(t, contains('min_confidence: 0.5\r\n'));
    });
    test('remove keeps CRLF and trailing newline', () {
      final f = File(p.join(tmp.path, 'saropa_scan.yaml'))
        ..writeAsStringSync('exclude:\r\n  - a/**\r\n  - b/**\r\n');
      expect(removeExclude(f, 'a/**'), isTrue);
      expect(f.readAsStringSync(), 'exclude:\r\n  - b/**\r\n');
    });
    test('BOM + CRLF file is still parsed (no duplicate exclude: key)', () {
      final f = File(p.join(tmp.path, 'saropa_scan.yaml'))
        ..writeAsBytesSync(<int>[
          ..._bom,
          ...utf8.encode('exclude:\r\n  - a/**\r\n'),
        ]);
      expect(readExcludes(f), <String>['a/**']);
      expect(addExclude(f, 'b/**'), isTrue);
      final t = f.readAsStringSync();
      expect('exclude:'.allMatches(t), hasLength(1));
      expect(readExcludes(f), <String>['a/**', 'b/**']);
    });
    test('windows-style glob is quoted so YAML keeps the backslash', () {
      final f = File(p.join(tmp.path, 'saropa_scan.yaml'));
      addExclude(f, r'lib\gen\**');
      expect(readExcludes(f), <String>[r'lib\gen\**']);
    });
  });

  group('exclude-from / gitignore on disk', () {
    test('--exclude-from with BOM + CRLF', () {
      final f = File(p.join(tmp.path, 'ex.txt'))
        ..writeAsBytesSync(<int>[
          ..._bom,
          ...utf8.encode('# c\r\nlib/gen/**\r\n\r\nbuild/\r\n'),
        ]);
      expect(readExcludeFile(f.path), <String>['lib/gen/**', 'build/']);
    });
    test('walkDartFiles honours a BOM+CRLF .gitignore and returns / paths', () {
      Directory(p.join(tmp.path, 'lib', 'gen')).createSync(recursive: true);
      Directory(p.join(tmp.path, 'lib', 'src')).createSync(recursive: true);
      File(p.join(tmp.path, '.gitignore'))
          .writeAsBytesSync(<int>[..._bom, ...utf8.encode('gen/\r\n')]);
      File(p.join(tmp.path, 'lib', 'gen', 'a.dart')).writeAsStringSync('');
      File(p.join(tmp.path, 'lib', 'src', 'b.dart')).writeAsStringSync('');
      final got = walkDartFiles(
        root: tmp.path,
        starts: <String>[tmp.path],
        excludes: GlobSet(<String>[]),
      );
      expect(got, <String>['lib/src/b.dart']);
    });
  });

  group('fix text utils', () {
    test('SourceFile round-trips BOM and CRLF byte-for-byte', () {
      final bytes = <int>[..._bom, ...utf8.encode('void f() {\r\n}\r\n')];
      final sf = SourceFile.decode(bytes)!;
      expect(sf.bom, isTrue);
      expect(sf.eol, '\r\n');
      expect(sf.encode(sf.text), bytes);
    });
    test('normalizeEol converts LF edits into the file EOL', () {
      expect(normalizeEol('a\nb\r\nc', '\r\n'), 'a\r\nb\r\nc');
    });
    test('lineStarts treats CRLF as one break', () {
      expect(lineStarts('a\r\nb\r\n'), <int>[0, 3, 6]);
    });
    test('atomicWrite replaces an existing file and leaves no temp file', () {
      final f = File(p.join(tmp.path, 'a.dart'))..writeAsStringSync('old');
      atomicWrite(f.path, utf8.encode('new'), root: tmp.path);
      expect(f.readAsStringSync(), 'new');
      expect(File('${f.path}.saropa_tmp').existsSync(), isFalse);
    });
  });

  group('undo journal with windows-style paths', () {
    test('writeJournal stores "/" paths even for backslash keys', () {
      final id = writeJournal(
        tmp.path,
        <String, List<int>>{r'lib\a.dart': utf8.encode('x')},
        <String, List<int>>{r'lib\a.dart': utf8.encode('y')},
      );
      final m = jsonDecode(
        File(p.join(tmp.path, '.saropa', 'scan', 'undo', id, 'manifest.json'))
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(((m['files'] as List).single as Map)['path'], 'lib/a.dart');
    });
    for (final bad in <String>[
      r'C:\Windows\x.dart',
      r'..\..\x.dart',
      r'\\server\share\x.dart',
      '/etc/passwd',
      r'c:x.dart',
    ]) {
      test('restore refuses manifest path $bad', () {
        final id = writeJournal(
          tmp.path,
          <String, List<int>>{'a.dart': utf8.encode('x')},
          <String, List<int>>{'a.dart': utf8.encode('y')},
        );
        final mf = File(
          p.join(tmp.path, '.saropa', 'scan', 'undo', id, 'manifest.json'),
        );
        final m = jsonDecode(mf.readAsStringSync()) as Map<String, dynamic>;
        ((m['files'] as List).single as Map)['path'] = bad;
        mf.writeAsStringSync(jsonEncode(m));
        File(p.join(tmp.path, 'a.dart')).writeAsStringSync('y');
        expect(
          () => restoreJournal(tmp.path, runId: id, force: true),
          throwsA(isA<StateError>()),
        );
      });
    }
  });

  group('provenance comments strip', () {
    const String line = '// saropa_scan: some_rule [abc1234]';
    test('standalone comment line removed with its CRLF', () {
      final out = stripProvenanceComments(
        'void f() {\r\n  $line\r\n  x();\r\n}\r\n',
      );
      expect(out, 'void f() {\r\n  x();\r\n}\r\n');
    });
    test('tree strip keeps BOM + CRLF and reports "/" paths', () {
      final f = File(p.join(tmp.path, 'lib', 'sub', 'a.dart'))
        ..createSync(recursive: true);
      final src = 'void f() {\r\n  $line\r\n  x();\r\n}\r\n';
      f.writeAsBytesSync(<int>[..._bom, ...utf8.encode(src)]);
      final rep = stripCommentsInTree(tmp.path);
      expect(rep.changed, <String>['lib/sub/a.dart']);
      expect(f.readAsBytesSync(), <int>[
        ..._bom,
        ...utf8.encode('void f() {\r\n  x();\r\n}\r\n'),
      ]);
      expect(File('${f.path}.saropa_tmp').existsSync(), isFalse);
    });
  });

  group('reports', () {
    Finding finding(String file) => Finding(
          kind: 'replaceable',
          ruleId: 'r',
          file: file,
          range: const Range(startLine: 1, startCol: 1, endLine: 1, endCol: 2),
          severity: 'info',
          message: 'm',
        );
    test('SARIF uri is a forward-slash, percent-encoded URI reference', () {
      final s = renderSarif(<Finding>[finding(r'my pkg\lib\a b.dart')]);
      expect(s, contains('"uri": "my%20pkg/lib/a%20b.dart"'));
    });
    test(
      'JSON keeps the finding file verbatim (callers must pass "/" paths)',
      () {
        final j = renderJson(<Finding>[finding('lib/a.dart')]);
        expect(j, contains('"file": "lib/a.dart"'));
      },
    );
  });

  group('pre-commit hook script', () {
    test(
      'uses LF only and a clean shebang (CR after #!/bin/sh breaks git-bash)',
      () {
        final s = hookScript();
        expect(s, startsWith('#!/bin/sh\n'));
        expect(s, isNot(contains('\r')));
      },
    );
    test(
      'windows executable path is single-quoted so backslashes stay literal',
      () {
        final s = hookScript(command: r'C:\tools\saropa_scan.exe');
        expect(s, contains(r"SAROPA_SCAN='C:\tools\saropa_scan.exe'"));
      },
    );
    test('parseStagedDart handles NUL lists with unicode and spaces', () {
      expect(
        parseStagedDart('lib/é a.dart\u0000README.md\u0000lib/b.dart\u0000'),
        <String>['lib/é a.dart', 'lib/b.dart'],
      );
    });
  });
}
