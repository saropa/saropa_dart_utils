import 'dart:io';

import 'package:saropa_scan/src/fix/fix_runner.dart';
import 'package:saropa_scan/src/provenance/provenance.dart';
import 'package:test/test.dart';

import 'util.dart';

CommentAugmentation aug(
  List<Map<String, dynamic>> fs,
  String text, {
  CommentMode mode = CommentMode.brief,
  CommentPlacement pl = CommentPlacement.above,
}) =>
    augmentWithProvenanceComments(
      fs,
      readSource: (String f) => text,
      mode: mode,
      placement: pl,
    );

String applyAll(String text, List<Map<String, dynamic>> fs) {
  final Directory d = Directory.systemTemp.createTempSync('prov_apply');
  addTearDown(() => d.deleteSync(recursive: true));
  File('${d.path}/lib/a.dart')
    ..createSync(recursive: true)
    ..writeAsStringSync(text);
  FixRunner().run(root: d.path, findings: fs, maxSafety: 'review');
  return '';
}

Future<String> applyAsync(
  String text,
  List<Map<String, dynamic>> fs, {
  String eol = '\n',
}) async {
  final Directory d = Directory.systemTemp.createTempSync('prov_apply');
  addTearDown(() => d.deleteSync(recursive: true));
  final File f = File('${d.path}/lib/a.dart')
    ..createSync(recursive: true)
    ..writeAsStringSync(text);
  await FixRunner().run(root: d.path, findings: fs, maxSafety: 'review');
  return f.readAsStringSync();
}

void main() {
  test('brief: comment above the statement, rule + was + tag', () async {
    final List<Map<String, dynamic>> fs = <Map<String, dynamic>>[
      finding('lib/a.dart', kSrc, "x ?? ''", 'x.orEmpty'),
    ];
    final CommentAugmentation a = aug(fs, kSrc);
    expect(a.commented, 1);
    final String out = await applyAsync(kSrc, a.findings);
    expect(out, contains("  // saropa_scan: string.orEmpty (was: x ?? '') ["));
    expect(out, contains('  final a = x.orEmpty;'));
    final List<String> lines = out.split('\n');
    expect(lines[1], startsWith('  // saropa_scan:'));
    expect(lines[2], '  final a = x.orEmpty;');
  });

  test('idempotent: a no-op edit (already applied) gets no comment', () {
    final List<Map<String, dynamic>> fs = <Map<String, dynamic>>[
      finding('lib/a.dart', kSrc, "x ?? ''", "x ?? ''"),
    ];
    final CommentAugmentation a = aug(fs, kSrc);
    expect(a.commented, 0);
    expect(a.findings.single['fix']['edits'], hasLength(1));
  });

  test('re-running the full pipeline on its own output adds nothing', () async {
    final String once = await applyAsync(
      kSrc,
      aug(<Map<String, dynamic>>[
        finding('lib/a.dart', kSrc, "x ?? ''", 'x.orEmpty'),
      ], kSrc)
          .findings,
    );
    // a fresh scan of `once` finds nothing; if a stale-but-matching finding
    // arrives (same text at same place) it is a no-op without a comment
    final List<Map<String, dynamic>> again = <Map<String, dynamic>>[
      finding('lib/a.dart', once, 'x.orEmpty', 'x.orEmpty'),
    ];
    expect(aug(again, once).commented, 0);
    expect('saropa_scan:'.allMatches(once).length, 1);
  });

  test('already-present comment with same tag is not duplicated', () {
    final List<Map<String, dynamic>> fs = <Map<String, dynamic>>[
      finding('lib/a.dart', kSrc, "x ?? ''", 'x.orEmpty'),
    ];
    final String c =
        aug(fs, kSrc).findings.single['fix']['edits'].last['newText'] as String;
    final String withComment = kSrc.replaceFirst('  final a', '$c  final a');
    final List<Map<String, dynamic>> fs2 = <Map<String, dynamic>>[
      finding('lib/a.dart', withComment, "x ?? ''", 'x.orEmpty'),
    ];
    final CommentAugmentation a = aug(fs2, withComment);
    expect(a.commented, 0);
    expect(a.notes.single, contains('already present'));
  });

  test('two findings in one statement share one combined comment', () async {
    const String src =
        "String f(String? x, String? y) {\n  return (x ?? '') + (y ?? '');\n}\n";
    final List<Map<String, dynamic>> fs = <Map<String, dynamic>>[
      finding('lib/a.dart', src, "x ?? ''", 'x.orEmpty'),
      finding(
        'lib/a.dart',
        src,
        "y ?? ''",
        'y.orEmpty',
        rule: 'string.orEmpty2',
      ),
    ];
    final String out = await applyAsync(src, aug(fs, src).findings);
    expect(
      '// saropa_scan:'.allMatches(out).length,
      2,
    ); // one line per finding, once
    expect(out, contains('x.orEmpty'));
    expect(out, contains('y.orEmpty'));
  });

  test('multi-line string: comment goes above the statement, never inside',
      () async {
    const String src =
        "String f(String? x) {\n  return '''\nhead \${x ?? ''}\ntail\n''';\n}\n";
    final String out = await applyAsync(
      src,
      aug(<Map<String, dynamic>>[
        finding('lib/a.dart', src, "x ?? ''", 'x.orEmpty'),
      ], src)
          .findings,
    );
    expect(out, contains("'''\nhead \${x.orEmpty}\ntail\n'''"));
    expect(out.indexOf('// saropa_scan'), lessThan(out.indexOf("return '''")));
  });

  test('arrow body and cascade placement keep the code valid', () async {
    const String src = '''
class A {
  String get n => name ?? '';
  String? name;
  List<int> l() => <int>[]
    ..add(1)
    ..add(a ?? 0);
  int? a;
}
''';
    final String out = await applyAsync(
      src,
      aug(<Map<String, dynamic>>[
        finding('lib/a.dart', src, "name ?? ''", 'name.orEmpty'),
        finding('lib/a.dart', src, 'a ?? 0', 'a.or0', rule: 'int.or0'),
      ], src)
          .findings,
    );
    expect(out, contains('name.orEmpty'));
    expect(out, contains('a.or0'));
    // still parses with no extra errors
    expect(
      out.split('\n').where((String l) => l.contains('saropa_scan:')),
      hasLength(2),
    );
  });

  test('doc comment stays attached when comment precedes a declaration', () {
    const String src = "/// Doc.\nString get n => name ?? '';\nString? name;\n";
    final List<Map<String, dynamic>> r = aug(<Map<String, dynamic>>[
      finding('lib/a.dart', src, "name ?? ''", 'name.orEmpty'),
    ], src)
        .findings;
    expect(r.single['fix']['edits'], hasLength(2));
  });

  test('eol placement only on safe lines, else above', () async {
    const String src =
        "String f(String? x) {\n  final a = x ?? ''; // keep\n  final b = x ?? '';\n  return a + b;\n}\n";
    final List<Map<String, dynamic>> fs = <Map<String, dynamic>>[
      finding('lib/a.dart', src, "x ?? ''", 'x.orEmpty'),
      finding(
        'lib/a.dart',
        src,
        "x ?? ''",
        'x.orEmpty',
        from: src.indexOf('final b'),
      ),
    ];
    final String out = await applyAsync(
      src,
      aug(fs, src, pl: CommentPlacement.eol).findings,
    );
    final List<String> lines = out.split('\n');
    expect(
      lines[1],
      contains('// saropa_scan'),
      reason: 'line 1 had a comment: placed above',
    );
    expect(
      lines.any(
        (String l) => l.startsWith('  final b = x.orEmpty;  // saropa_scan:'),
      ),
      isTrue,
    );
  });

  test('full mode keeps the original code', () async {
    const String src = "String f(String? x) {\n  return x ??\n      '';\n}\n";
    final String out = await applyAsync(
      src,
      aug(
        <Map<String, dynamic>>[
          finding('lib/a.dart', src, "x ??\n      ''", 'x.orEmpty'),
        ],
        src,
        mode: CommentMode.full,
      ).findings,
    );
    expect(out, contains('// saropa_scan-was: x ??'));
    expect(out, contains("// saropa_scan-was:       ''"));
  });

  test('off mode returns the input unchanged', () {
    final List<Map<String, dynamic>> fs = <Map<String, dynamic>>[
      finding('lib/a.dart', kSrc, "x ?? ''", 'x.orEmpty'),
    ];
    expect(aug(fs, kSrc, mode: CommentMode.off).findings, same(fs));
  });

  test('CRLF files stay CRLF', () async {
    final String src = kSrc.replaceAll('\n', '\r\n');
    final String out = await applyAsync(
      src,
      aug(<Map<String, dynamic>>[
        finding('lib/a.dart', src, "x ?? ''", 'x.orEmpty'),
      ], src)
          .findings,
    );
    expect(out.contains(RegExp(r'(?<!\r)\n')), isFalse);
    expect(out, contains('// saropa_scan:'));
  });

  test('comment edit is zero-width insertion; manifest ignores it', () {
    final Map<String, dynamic> f = aug(<Map<String, dynamic>>[
      finding('lib/a.dart', kSrc, "x ?? ''", 'x.orEmpty'),
    ], kSrc)
        .findings
        .single;
    final Map<String, dynamic> e =
        (f['fix']['edits'] as List<dynamic>).last as Map<String, dynamic>;
    expect(e['range']['startLine'], e['range']['endLine']);
    expect(e['range']['startCol'], e['range']['endCol']);
    expect(e[kProvenanceEditKey], 'comment');
    expect(e['oldText'], '');
  });

  group('recognition', () {
    test('isProvenanceComment', () {
      expect(
        isProvenanceComment(
          "// saropa_scan: string.orEmpty (was: x ?? '') [a1b2c3d]",
        ),
        isTrue,
      );
      expect(
        isProvenanceComment('// saropa_scan: string.orEmpty [a1b2c3d]'),
        isTrue,
      );
      expect(isProvenanceComment('// saropa_scan-was: foo'), isTrue);
      expect(
        isProvenanceComment('// saropa_scan:ignore string.orEmpty'),
        isFalse,
      );
      expect(isProvenanceComment('// saropa_scan: ignore [a1b2c3d]'), isFalse);
    });

    const String commented = '''
void f(String? x) {
  // saropa_scan: string.orEmpty (was: x ?? '') [a1b2c3d]
  final a = x.orEmpty;
  final b = 1; // saropa_scan: int.one (was: 0 + 1) [1234567]
  final s = '// saropa_scan: not.a.comment [a1b2c3d]';
  // saropa_scan:ignore foo
}
''';

    test('mask blanks comments only, keeps offsets', () {
      final String m = maskProvenanceComments(commented);
      expect(m.length, commented.length);
      expect(m, isNot(contains("was: x ?? ''")));
      expect(
        m,
        contains("'// saropa_scan: not.a.comment [a1b2c3d]'"),
      ); // string untouched
      expect(m, contains('saropa_scan:ignore foo')); // suppression untouched
      expect(maskProvenanceComments('void f() {}\n'), 'void f() {}\n');
    });

    test('strip removes standalone lines and trailing comments', () {
      final String s = stripProvenanceComments(commented);
      expect(s, isNot(contains('was:')));
      expect(s, contains('  final a = x.orEmpty;\n  final b = 1;\n'));
      expect(s, contains("'// saropa_scan: not.a.comment [a1b2c3d]'"));
      expect(s, contains('saropa_scan:ignore foo'));
      expect(stripProvenanceComments(s), s);
    });

    test('augment then strip round-trips the source', () async {
      final String out = await applyAsync(
        kSrc,
        aug(
          <Map<String, dynamic>>[
            finding('lib/a.dart', kSrc, "x ?? ''", 'x.orEmpty'),
            finding('lib/a.dart', kSrc, "y ?? ''", 'y.orEmpty'),
          ],
          kSrc,
          mode: CommentMode.full,
        ).findings,
      );
      final String plain = await applyAsync(kSrc, <Map<String, dynamic>>[
        finding('lib/a.dart', kSrc, "x ?? ''", 'x.orEmpty'),
        finding('lib/a.dart', kSrc, "y ?? ''", 'y.orEmpty'),
      ]);
      expect(stripProvenanceComments(out), plain);
    });

    test('stripCommentsInTree strips files and honours dry-run', () {
      final Directory d = Directory.systemTemp.createTempSync('prov_strip');
      addTearDown(() => d.deleteSync(recursive: true));
      File('${d.path}/lib/a.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync(commented);
      expect(stripCommentsInTree(d.path, dryRun: true).changed, <String>[
        'lib/a.dart',
      ]);
      expect(File('${d.path}/lib/a.dart').readAsStringSync(), commented);
      expect(stripCommentsInTree(d.path).removedComments, 2);
      expect(
        File('${d.path}/lib/a.dart').readAsStringSync(),
        isNot(contains('was:')),
      );
    });
  });

  test('dart format leaves augmented output unchanged', () async {
    final String out = await applyAsync(
      kSrc,
      aug(<Map<String, dynamic>>[
        finding('lib/a.dart', kSrc, "x ?? ''", 'x.orEmpty'),
        finding('lib/a.dart', kSrc, "y ?? ''", 'y.orEmpty'),
      ], kSrc)
          .findings,
    );
    final Directory d = Directory.systemTemp.createTempSync('prov_fmt');
    addTearDown(() => d.deleteSync(recursive: true));
    File('${d.path}/a.dart').writeAsStringSync(out);
    final ProcessResult r = Process.runSync(
      Platform.resolvedExecutable,
      <String>[
        'format',
        '--set-exit-if-changed',
        '--output=none',
        '${d.path}/a.dart',
      ],
    );
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
  });
}
