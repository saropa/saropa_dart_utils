import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/fix/fix_runner.dart';
import 'package:saropa_scan/src/fix/imports.dart';
import 'package:saropa_scan/src/fix/diff.dart';
import 'package:test/test.dart';

const String kExt = 'package:saropa_dart_utils/string/string_extensions.dart';

late Directory tmp;

void write(String rel, String content, {List<int>? bytes}) {
  final File f = File(p.join(tmp.path, rel))..createSync(recursive: true);
  f.writeAsBytesSync(bytes ?? utf8.encode(content));
}

String read(String rel) => File(p.join(tmp.path, rel)).readAsStringSync();

/// Finding replacing the [nth] occurrence of [needle] in file [rel].
Map<String, dynamic> finding(
  String rel,
  String needle,
  String newText, {
  List<String> imports = const <String>[],
  String safety = 'safe',
  String ruleId = 'r1',
  int nth = 0,
  Map<String, List<String>>? symbols,
  String? snippet,
  bool useFileForEdit = true,
}) {
  final String text = utf8.decode(
    File(p.join(tmp.path, rel)).readAsBytesSync(),
  );
  int off = -1;
  for (int i = 0; i <= nth; i++) {
    off = text.indexOf(needle, off + 1);
  }
  expect(off, greaterThanOrEqualTo(0), reason: 'needle "$needle" missing');
  Map<String, int> pos(int o) {
    final String before = text.substring(0, o);
    final int line = RegExp(r'\r\n|\n|\r').allMatches(before).length + 1;
    final int ls = before.lastIndexOf(RegExp(r'[\n\r]')) + 1;
    return <String, int>{'l': line, 'c': o - ls + 1};
  }

  final Map<String, int> a = pos(off), b = pos(off + needle.length);
  final Map<String, dynamic> range = <String, dynamic>{
    'startLine': a['l'],
    'startCol': a['c'],
    'endLine': b['l'],
    'endCol': b['c'],
  };
  return <String, dynamic>{
    'kind': 'replaceable',
    'ruleId': ruleId,
    'file': rel,
    'range': range,
    'snippet': snippet ?? needle,
    'fix': <String, dynamic>{
      'safety': safety,
      'edits': <Map<String, dynamic>>[
        <String, dynamic>{'file': rel, 'range': range, 'newText': newText},
      ],
      'addImports': imports,
      if (symbols != null) 'importSymbols': symbols,
    },
  };
}

void main() {
  setUp(() => tmp = Directory.systemTemp.createTempSync('fixtest'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<FixResult> go(
    List<Map<String, dynamic>> f, {
    String safety = 'safe',
    bool dry = false,
    Set<String>? rules,
  }) =>
      FixRunner().run(
        root: tmp.path,
        findings: f,
        maxSafety: safety,
        dryRun: dry,
        rules: rules,
      );

  group('edits', () {
    test('applies several edits bottom-up in one file', () async {
      write(
        'lib/a.dart',
        'void f(String? s, String? t) {\n  final a = s == null || s.isEmpty;\n  final b = t == null || t.isEmpty;\n}\n',
      );
      final FixResult r = await go(<Map<String, dynamic>>[
        finding(
          'lib/a.dart',
          's == null || s.isEmpty',
          's.isNullOrEmpty',
          imports: <String>[kExt],
        ),
        finding(
          'lib/a.dart',
          't == null || t.isEmpty',
          't.isNullOrEmpty',
          imports: <String>[kExt],
        ),
      ]);
      expect(r.appliedCount, 2);
      expect(
        read('lib/a.dart'),
        "import '$kExt';\n\nvoid f(String? s, String? t) {\n  final a = s.isNullOrEmpty;\n  final b = t.isNullOrEmpty;\n}\n",
      );
    });

    test('overlapping edits: second is skipped, file stays valid', () async {
      write('lib/a.dart', 'int f() => 1 + 2 + 3;\n');
      final FixResult r = await go(<Map<String, dynamic>>[
        finding('lib/a.dart', '1 + 2 + 3', '6', ruleId: 'outer'),
        finding('lib/a.dart', '2 + 3', '5', ruleId: 'inner'),
      ]);
      expect(r.appliedCount, 1);
      expect(r.skipped.single.reason, contains('overlap'));
      expect(read('lib/a.dart'), 'int f() => 6;\n');
    });

    test('adjacent edits are not overlapping', () async {
      write('lib/a.dart', 'int f() => 1+2;\n');
      final FixResult r = await go(<Map<String, dynamic>>[
        finding('lib/a.dart', '1', 'one'),
        finding('lib/a.dart', '+', ' + '),
        finding('lib/a.dart', '2', 'two'),
      ]);
      expect(r.appliedCount, 3);
      expect(read('lib/a.dart'), 'int f() => one + two;\n');
    });

    test('identical duplicate edits are deduped', () async {
      write('lib/a.dart', 'int f() => 1;\n');
      final Map<String, dynamic> a = finding('lib/a.dart', '1', '2');
      final FixResult r = await go(<Map<String, dynamic>>[a, a]);
      expect(r.appliedCount, 2);
      expect(read('lib/a.dart'), 'int f() => 2;\n');
    });

    test('CRLF preserved incl. multi-line newText and inserted import',
        () async {
      write(
        'lib/a.dart',
        "import 'dart:io';\r\n\r\nvoid f(String? s) {\r\n  final a = s == null || s.isEmpty;\r\n}\r\n",
      );
      final FixResult r = await go(<Map<String, dynamic>>[
        finding(
          'lib/a.dart',
          's == null || s.isEmpty',
          'x(\n    s)',
          imports: <String>[kExt],
        ),
      ]);
      expect(r.appliedCount, 1);
      final String out = read('lib/a.dart');
      expect(out.contains(RegExp(r'(?<!\r)\n')), isFalse, reason: 'no bare LF');
      expect(
        out,
        "import 'dart:io';\r\n\r\nimport '$kExt';\r\n\r\nvoid f(String? s) {\r\n  final a = x(\r\n    s);\r\n}\r\n",
      );
    });

    test('CRLF column math is correct on later lines', () async {
      write('lib/a.dart', 'int a = 1;\r\nint b = 2;\r\nint c = 3;\r\n');
      await go(<Map<String, dynamic>>[finding('lib/a.dart', '3', '9')]);
      expect(read('lib/a.dart'), 'int a = 1;\r\nint b = 2;\r\nint c = 9;\r\n');
    });

    test('BOM preserved', () async {
      write(
        'lib/a.dart',
        '',
        bytes: <int>[0xEF, 0xBB, 0xBF, ...utf8.encode('int a = 1;\n')],
      );
      await go(<Map<String, dynamic>>[finding('lib/a.dart', '1', '2')]);
      final List<int> b =
          File(p.join(tmp.path, 'lib/a.dart')).readAsBytesSync();
      expect(b.take(3), <int>[0xEF, 0xBB, 0xBF]);
      expect(utf8.decode(b.skip(3).toList()), 'int a = 2;\n');
    });

    test('no temp files left behind', () async {
      write('lib/a.dart', 'int a = 1;\n');
      await go(<Map<String, dynamic>>[finding('lib/a.dart', '1', '2')]);
      expect(
        Directory(p.join(tmp.path, 'lib'))
            .listSync()
            .map((e) => p.basename(e.path)),
        <String>['a.dart'],
      );
    });

    test('out-of-bounds range and path escape are skipped', () async {
      write('lib/a.dart', 'int a = 1;\n');
      final Map<String, dynamic> f = finding('lib/a.dart', '1', '2');
      (f['fix'] as Map<String, dynamic>)['edits'] = <Map<String, dynamic>>[
        <String, dynamic>{
          'file': 'lib/a.dart',
          'range': <String, int>{
            'startLine': 40,
            'startCol': 1,
            'endLine': 40,
            'endCol': 2,
          },
          'newText': 'x',
        },
      ];
      final Map<String, dynamic> g = finding('lib/a.dart', '1', '2');
      ((g['fix'] as Map<String, dynamic>)['edits'] as List<dynamic>)[0]
          ['file'] = '../evil.dart';
      final FixResult r = await go(<Map<String, dynamic>>[f, g]);
      expect(r.appliedCount, 0);
      expect(r.skipped.length, 2);
      expect(read('lib/a.dart'), 'int a = 1;\n');
    });
  });

  group('safety, rules, dry-run', () {
    test('safety tiers gate fixes', () async {
      write('lib/a.dart', 'var a = one; var b = two; var c = three;\n');
      // Findings are regenerated per step: ranges shift after each fix.
      List<Map<String, dynamic>> fs(Map<String, String> m) =>
          <Map<String, dynamic>>[
            finding('lib/a.dart', m['one'] ?? 'one', 'A', safety: 'safe'),
            finding('lib/a.dart', m['two'] ?? 'two', 'B', safety: 'review'),
            finding('lib/a.dart', m['three'] ?? 'three', 'C', safety: 'unsafe'),
          ];
      await go(fs(<String, String>{}));
      expect(read('lib/a.dart'), 'var a = A; var b = two; var c = three;\n');
      await go(<Map<String, dynamic>>[
        fs(<String, String>{'one': 'A'})[1],
      ], safety: 'review');
      expect(read('lib/a.dart'), 'var a = A; var b = B; var c = three;\n');
      // an unsafe fix is withheld at 'review' and applied at 'unsafe'
      final Map<String, dynamic> u = finding(
        'lib/a.dart',
        'three',
        'C',
        safety: 'unsafe',
      );
      await go(<Map<String, dynamic>>[u], safety: 'review');
      expect(read('lib/a.dart'), contains('three'));
      await go(<Map<String, dynamic>>[u], safety: 'unsafe');
      expect(read('lib/a.dart'), 'var a = A; var b = B; var c = C;\n');
    });

    test('rule filter', () async {
      write('lib/a.dart', 'int a = 1; int b = 2;\n');
      await go(
        <Map<String, dynamic>>[
          finding('lib/a.dart', '1', '10', ruleId: 'x'),
          finding('lib/a.dart', '2', '20', ruleId: 'y'),
        ],
        rules: <String>{'y'},
      );
      expect(read('lib/a.dart'), 'int a = 1; int b = 20;\n');
    });

    test('dry run writes nothing, no journal, produces unified diff', () async {
      write(
        'lib/a.dart',
        'void f(String? s) {\n  s == null || s.isEmpty;\n}\n',
      );
      final FixResult r = await go(<Map<String, dynamic>>[
        finding(
          'lib/a.dart',
          's == null || s.isEmpty',
          's.isNullOrEmpty',
          imports: <String>[kExt],
        ),
      ], dry: true);
      expect(r.runId, isNull);
      expect(r.changedFiles, <String>['lib/a.dart']);
      expect(read('lib/a.dart'), startsWith('void f'));
      expect(
          Directory(p.join(tmp.path, '.saropa', 'scan')).existsSync(), isFalse);
      expect(r.diff, contains('--- a/lib/a.dart'));
      expect(r.diff, contains('+import \'$kExt\';'));
      expect(r.diff, contains('-  s == null || s.isEmpty;'));
      expect(r.diff, contains('+  s.isNullOrEmpty;'));
    });

    test('findings without fix are ignored', () async {
      write('lib/a.dart', 'int a = 1;\n');
      final FixResult r = await go(<Map<String, dynamic>>[
        <String, dynamic>{'ruleId': 'x', 'file': 'lib/a.dart'},
      ]);
      expect(r.appliedCount, 0);
      expect(r.skipped, isEmpty);
    });
  });

  group('idempotency and staleness', () {
    test('second run with the same findings is a no-op', () async {
      write(
        'lib/a.dart',
        'void f(String? s) {\n  s == null || s.isEmpty;\n}\n',
      );
      final List<Map<String, dynamic>> fs = <Map<String, dynamic>>[
        finding(
          'lib/a.dart',
          's == null || s.isEmpty',
          's.isNullOrEmpty',
          imports: <String>[kExt],
        ),
      ];
      final FixResult a = await go(fs);
      final String after = read('lib/a.dart');
      expect(a.appliedCount, 1);
      final FixResult b = await go(fs);
      expect(b.appliedCount, 0);
      expect(b.changedFiles, isEmpty);
      expect(read('lib/a.dart'), after);
    });

    test('stale finding (text shifted) is skipped by snippet check', () async {
      write('lib/a.dart', 'int a = 1;\nint b = 2;\n');
      final Map<String, dynamic> f = finding(
        'lib/a.dart',
        '2',
        '20',
        snippet: '2',
      );
      write('lib/a.dart', '// new line\nint a = 1;\nint b = 2;\n'); // shifted
      final FixResult r = await go(<Map<String, dynamic>>[f]);
      expect(r.appliedCount, 0);
      expect(r.skipped.single.reason, contains('stale'));
    });
  });

  group('imports', () {
    test('skipped when already imported directly', () async {
      write('lib/a.dart', "import '$kExt';\n\nint a = 1;\n");
      await go(<Map<String, dynamic>>[
        finding('lib/a.dart', '1', '2', imports: <String>[kExt]),
      ]);
      expect(read('lib/a.dart'), "import '$kExt';\n\nint a = 2;\n");
    });

    test('skipped when imported via barrel', () async {
      write(
        'lib/a.dart',
        "import 'package:saropa_dart_utils/saropa_dart_utils.dart';\n\nint a = 1;\n",
      );
      await go(<Map<String, dynamic>>[
        finding('lib/a.dart', '1', '2', imports: <String>[kExt]),
      ]);
      expect(
        read('lib/a.dart'),
        "import 'package:saropa_dart_utils/saropa_dart_utils.dart';\n\nint a = 2;\n",
      );
    });

    test('alphabetical placement within package group, dart: first', () async {
      write(
        'lib/a.dart',
        "import 'dart:async';\nimport 'package:a/a.dart';\nimport 'package:z/z.dart';\nimport 'b.dart';\n\nint a = 1;\n",
      );
      await go(<Map<String, dynamic>>[
        finding('lib/a.dart', '1', '2', imports: <String>[kExt]),
      ]);
      expect(
        read('lib/a.dart'),
        startsWith(
          "import 'dart:async';\nimport 'package:a/a.dart';\nimport '$kExt';\nimport 'package:z/z.dart';\nimport 'b.dart';\n",
        ),
      );
    });

    test('new group goes before relative with separating blank', () async {
      write(
        'lib/a.dart',
        "import 'dart:async';\n\nimport 'b.dart';\n\nint a = 1;\n",
      );
      await go(<Map<String, dynamic>>[
        finding('lib/a.dart', '1', '2', imports: <String>[kExt]),
      ]);
      expect(
        read('lib/a.dart'),
        "import 'dart:async';\n\nimport '$kExt';\n\nimport 'b.dart';\n\nint a = 2;\n",
      );
    });

    test('after last import when largest', () async {
      write('lib/a.dart', "import 'dart:async';\n\nint a = 1;\n");
      await go(<Map<String, dynamic>>[
        finding('lib/a.dart', '1', '2', imports: <String>[kExt]),
      ]);
      expect(
        read('lib/a.dart'),
        "import 'dart:async';\n\nimport '$kExt';\n\nint a = 2;\n",
      );
    });

    test('keeps comment attached to following import with it', () async {
      write(
        'lib/a.dart',
        "// header\n\n// why b\nimport 'b.dart';\n\nint a = 1;\n",
      );
      await go(<Map<String, dynamic>>[
        finding('lib/a.dart', '1', '2', imports: <String>[kExt]),
      ]);
      expect(
        read('lib/a.dart'),
        "// header\n\nimport '$kExt';\n\n// why b\nimport 'b.dart';\n\nint a = 2;\n",
      );
    });

    test('no imports, after library directive; and plain file', () async {
      write('lib/a.dart', 'library foo;\n\nint a = 1;\n');
      write('lib/b.dart', '/// doc\nint a = 1;\n');
      await go(<Map<String, dynamic>>[
        finding('lib/a.dart', '1', '2', imports: <String>[kExt]),
        finding('lib/b.dart', '1', '2', imports: <String>[kExt]),
      ]);
      expect(
        read('lib/a.dart'),
        "library foo;\n\nimport '$kExt';\n\nint a = 2;\n",
      );
      expect(read('lib/b.dart'), "import '$kExt';\n\n/// doc\nint a = 2;\n");
    });

    test('double-quote files get double quotes', () async {
      write('lib/a.dart', 'import "dart:async";\n\nint a = 1;\n');
      await go(<Map<String, dynamic>>[
        finding('lib/a.dart', '1', '2', imports: <String>[kExt]),
      ]);
      expect(read('lib/a.dart'), contains('import "$kExt";'));
    });

    test('prefixed import does not satisfy; plain import added', () async {
      write('lib/a.dart', "import '$kExt' as su;\n\nint a = 1;\n");
      await go(<Map<String, dynamic>>[
        finding('lib/a.dart', '1', '2', imports: <String>[kExt]),
      ]);
      final String out = read('lib/a.dart');
      expect(out, contains("import '$kExt' as su;"));
      expect(RegExp("import '$kExt';").allMatches(out).length, 1);
    });

    test('show combinator extended when symbols known', () async {
      write('lib/a.dart', "import '$kExt' show Foo;\n\nint a = 1;\n");
      await go(<Map<String, dynamic>>[
        finding(
          'lib/a.dart',
          '1',
          '2',
          imports: <String>[kExt],
          symbols: <String, List<String>>{
            kExt: <String>['Bar'],
          },
        ),
      ]);
      expect(
        read('lib/a.dart'),
        "import '$kExt' show Bar, Foo;\n\nint a = 2;\n",
      );
    });

    test(
      'hide combinator trimmed when symbols known; dropped when empty',
      () async {
        write('lib/a.dart', "import '$kExt' hide Bar;\n\nint a = 1;\n");
        await go(<Map<String, dynamic>>[
          finding(
            'lib/a.dart',
            '1',
            '2',
            imports: <String>[kExt],
            symbols: <String, List<String>>{
              kExt: <String>['Bar'],
            },
          ),
        ]);
        expect(read('lib/a.dart'), "import '$kExt';\n\nint a = 2;\n");
      },
    );

    test(
      'show present and symbols unknown -> fix blocked, file untouched',
      () async {
        write('lib/a.dart', "import '$kExt' show Foo;\n\nint a = 1;\n");
        final FixResult r = await go(<Map<String, dynamic>>[
          finding('lib/a.dart', '1', '2', imports: <String>[kExt]),
        ]);
        expect(r.appliedCount, 0);
        expect(r.skipped.single.reason, contains('unknown'));
        expect(read('lib/a.dart'), contains('int a = 1;'));
      },
    );

    test('name clash with local declaration blocks', () async {
      write('lib/a.dart', 'class Bar {}\nint a = 1;\n');
      final FixResult r = await go(<Map<String, dynamic>>[
        finding(
          'lib/a.dart',
          '1',
          '2',
          imports: <String>[kExt],
          symbols: <String, List<String>>{
            kExt: <String>['Bar'],
          },
        ),
      ]);
      expect(r.appliedCount, 0);
      expect(r.skipped.single.reason, contains('clash'));
    });

    test('part file: import goes into the library, not the part', () async {
      write('lib/lib.dart', "import 'dart:async';\n\npart 'p.dart';\n");
      write('lib/p.dart', "part of 'lib.dart';\n\nint a = 1;\n");
      final FixResult r = await go(<Map<String, dynamic>>[
        finding('lib/p.dart', '1', '2', imports: <String>[kExt]),
      ]);
      expect(r.changedFiles, <String>['lib/lib.dart', 'lib/p.dart']);
      expect(read('lib/p.dart'), "part of 'lib.dart';\n\nint a = 2;\n");
      expect(
        read('lib/lib.dart'),
        "import 'dart:async';\n\nimport '$kExt';\n\npart 'p.dart';\n",
      );
    });

    test('part of by library name', () async {
      write('lib/lib.dart', 'library mylib;\n\npart \'p.dart\';\n');
      write('lib/p.dart', 'part of mylib;\n\nint a = 1;\n');
      await go(<Map<String, dynamic>>[
        finding('lib/p.dart', '1', '2', imports: <String>[kExt]),
      ]);
      expect(read('lib/p.dart'), isNot(contains('import')));
      expect(read('lib/lib.dart'), contains("import '$kExt';"));
    });

    test('part file whose library is missing: skipped untouched', () async {
      write('lib/p.dart', "part of 'nope.dart';\n\nint a = 1;\n");
      final FixResult r = await go(<Map<String, dynamic>>[
        finding('lib/p.dart', '1', '2', imports: <String>[kExt]),
      ]);
      expect(r.appliedCount, 0);
      expect(read('lib/p.dart'), contains('int a = 1;'));
    });

    test('two findings requesting same import add it once', () async {
      write('lib/a.dart', 'int a = 1; int b = 2;\n');
      await go(<Map<String, dynamic>>[
        finding('lib/a.dart', '1', '10', imports: <String>[kExt]),
        finding('lib/a.dart', '2', '20', imports: <String>[kExt]),
      ]);
      expect(RegExp('import ').allMatches(read('lib/a.dart')).length, 1);
    });

    test(
      'ensureImport unit: existing import without trailing newline at EOF',
      () {
        final ImportOutcome o = ensureImport("import 'dart:io';", kExt, '\n');
        expect(o.text, "import 'dart:io';\n\nimport '$kExt';\n");
      },
    );
  });

  group('safety net', () {
    test('parse failure rolls the file back and keeps others', () async {
      write('lib/a.dart', 'int a = 1;\n');
      write('lib/b.dart', 'int b = 1;\n');
      final FixResult r = await go(<Map<String, dynamic>>[
        finding('lib/a.dart', '1', '2 +* (', ruleId: 'broken'),
        finding('lib/b.dart', '1', '2'),
      ]);
      expect(r.appliedCount, 1);
      expect(read('lib/a.dart'), 'int a = 1;\n');
      expect(read('lib/b.dart'), 'int b = 2;\n');
      expect(r.skipped.single.reason, contains('parse'));
    });

    test(
      'pre-existing syntax errors do not block a non-worsening fix',
      () async {
        write('lib/a.dart', 'int a = 1;\nint = ;\n');
        final FixResult r = await go(<Map<String, dynamic>>[
          finding('lib/a.dart', '1', '2'),
        ]);
        expect(r.appliedCount, 1);
      },
    );

    test('non-UTF8 file is skipped', () async {
      write('lib/a.dart', '', bytes: <int>[0xFF, 0xFE, 0x41]);
      final FixResult r = await go(<Map<String, dynamic>>[
        <String, dynamic>{
          'ruleId': 'x',
          'file': 'lib/a.dart',
          'fix': <String, dynamic>{
            'safety': 'safe',
            'edits': <Map<String, dynamic>>[
              <String, dynamic>{
                'file': 'lib/a.dart',
                'range': <String, int>{
                  'startLine': 1,
                  'startCol': 1,
                  'endLine': 1,
                  'endCol': 2,
                },
                'newText': 'x',
              },
            ],
          },
        },
      ]);
      expect(r.appliedCount, 0);
    });
  });

  group('undo', () {
    test('undo restores originals byte-for-byte (CRLF + BOM)', () async {
      final List<int> orig = <int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('int a = 1;\r\nint b = 2;\r\n'),
      ];
      write('lib/a.dart', '', bytes: orig);
      write('lib/b.dart', 'int b = 1;\n');
      final FixRunner runner = FixRunner();
      final FixResult r = await runner.run(
        root: tmp.path,
        findings: <Map<String, dynamic>>[
          finding('lib/a.dart', '1', '9', imports: <String>[kExt]),
          finding('lib/b.dart', '1', '9'),
        ],
      );
      expect(r.runId, isNotNull);
      final File manifest = File(
        p.join(tmp.path, '.saropa', 'scan', 'undo', r.runId!, 'manifest.json'),
      );
      expect(manifest.existsSync(), isTrue);
      await runner.undo(tmp.path);
      expect(File(p.join(tmp.path, 'lib/a.dart')).readAsBytesSync(), orig);
      expect(read('lib/b.dart'), 'int b = 1;\n');
      // already undone
      expect(() => runner.undo(tmp.path), throwsStateError);
    });

    test(
      'undo by runId picks the right run; refuses if file changed',
      () async {
        write('lib/a.dart', 'int a = 1;\n');
        final FixRunner runner = FixRunner();
        final FixResult r = await runner.run(
          root: tmp.path,
          findings: <Map<String, dynamic>>[finding('lib/a.dart', '1', '2')],
        );
        write('lib/a.dart', 'int a = 3;\n');
        await expectLater(
          runner.undo(tmp.path, runId: r.runId),
          throwsStateError,
        );
        expect(read('lib/a.dart'), 'int a = 3;\n');
        await runner.undo(tmp.path, runId: r.runId, force: true);
        expect(read('lib/a.dart'), 'int a = 1;\n');
      },
    );

    test('undo with no journal throws', () async {
      expect(() => FixRunner().undo(tmp.path), throwsStateError);
    });
  });

  group('diff', () {
    test('empty when equal; hunk headers for single change', () {
      expect(unifiedDiff('x', 'a\n', 'a\n'), '');
      final String d = unifiedDiff('x', 'a\nb\nc\n', 'a\nB\nc\n');
      expect(d, '--- a/x\n+++ b/x\n@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n');
    });
  });
}
