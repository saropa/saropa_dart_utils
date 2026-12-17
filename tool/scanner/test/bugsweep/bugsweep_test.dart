// Regression tests for the bug sweep (reviews' KNOWN BUGS).
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/cache.dart' show scannerVersion;
import 'package:saropa_scan/src/fix/fix_runner.dart' show FixRunner;
import 'package:saropa_scan/src/hash/hash.dart';
import 'package:saropa_scan/src/normalize/normalize.dart';
import 'package:saropa_scan/src/provenance/provenance.dart';
import 'package:saropa_scan/src/provenance/manifest.dart'
    show catalogDigestOfEntries;
import 'package:saropa_scan/src/report/report.dart' show toolVersion;
import 'package:saropa_scan/src/wow/redundant_helpers.dart';
import 'package:test/test.dart';

import '../provenance/util.dart';

String hashOf(String s) => exactHash(normalizeSource(s).tokens);

void main() {
  group('(1) catalog digest', () {
    test(
      'digest of loaded entries is not the empty-input hash and tracks content',
      () {
        const e1 = CatalogEntry(
          id: 'a',
          util: 'u',
          import: 'i',
          pattern: 'x',
          matcher: 'tokens',
        );
        const e2 = CatalogEntry(
          id: 'b',
          util: 'u',
          import: 'i',
          pattern: 'y',
          matcher: 'tokens',
        );
        final d = catalogDigestOfEntries(<CatalogEntry>[e1, e2]);
        expect(d, startsWith('sha256:'));
        expect(d, isNot(contains('e3b0c44298fc')));
        expect(
          catalogDigestOfEntries(<CatalogEntry>[e2, e1]),
          d,
          reason: 'order independent',
        );
        expect(catalogDigestOfEntries(<CatalogEntry>[e1]), isNot(d));
      },
    );
  });

  group('(2) verify-provenance and same-run commits', () {
    test(
      'a later scan commit of the same run touching the same file is not drift',
      () async {
        const a = "String a(String? x) {\n  return x ?? '';\n}\n";
        const b = "int b(int? n) {\n  return n ?? 0;\n}\n";
        final d = makeRepo(<String, String>{'lib/a.dart': '$a\n$b'});
        addTearDown(() => d.deleteSync(recursive: true));
        List<Map<String, dynamic>> all() => <Map<String, dynamic>>[
              ...scanDir(d, 'string.orEmpty', "x ?? ''", 'x.orEmpty'),
              ...scanDir(d, 'int.orZero', 'n ?? 0', 'n.orZero', safety: 'safe'),
            ];
        final rep = await runFixWithProvenance(
          root: d.path,
          findings: all(),
          config: gitCfg(per: CommitPer.rule),
          tool: kTool,
          rescan: () async => all(),
        );
        expect(rep.steps.where((s) => s.commit?.sha != null), hasLength(2));
        final v = await verifyProvenance(ProcessGitClient(d.path));
        expect(v.commitsChecked, 2);
        expect(v.issues, isEmpty, reason: v.toText());
        // A real later edit is still drift.
        File('${d.path}/lib/a.dart').writeAsStringSync(
          '// later\n${File('${d.path}/lib/a.dart').readAsStringSync()}',
        );
        git(d.path, <String>['commit', '-q', '-m', 'later', 'lib/a.dart']);
        final v2 = await verifyProvenance(ProcessGitClient(d.path));
        expect(
          v2.issues.where((i) => i.status == VerifyStatus.drifted),
          isNotEmpty,
        );
        expect(v2.hasErrors, isFalse);
      },
    );
  });

  group('(3) redundant helpers', () {
    test('demo local_helpers.dart: both planted helpers are found', () {
      final src = File('demo/lib/utils/local_helpers.dart').readAsStringSync();
      final r = findRedundantHelpers(<String, String>{
        'lib/utils/local_helpers.dart': src,
      });
      expect(
        r.map((f) => f['ruleId']),
        containsAll(<String>[
          'helper.string.capitalize',
          'helper.datetime.isSameDay',
        ]),
      );
    });

    test('two-parameter helper callers are redirected', () {
      final r = findRedundantHelpers(<String, String>{
        'a.dart':
            'bool same(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;\n'
                'bool f(DateTime x, DateTime y) => same(x, y);',
      });
      final edits = (r.single['fix'] as Map)['edits'] as List<dynamic>;
      expect(edits.any((e) => e['newText'] == 'x.isSameDay(y)'), isTrue);
    });

    test(
        'block body with early return and comments normalises to the ternary form',
        () {
      expect(
        normalizeBody(
          '{\n if (s.isEmpty) return s; // c\n return s[0].toUpperCase() + s.substring(1);\n}',
          <String>['s'],
        ),
        r'$0.isEmpty?$0:$0[0].toUpperCase()+$0.substring(1)',
      );
    });
  });

  group('(4) version single source', () {
    test('pubspec version == --version constant == cache constant', () {
      final m = RegExp(
        r'^version:\s*(\S+)',
        multiLine: true,
      ).firstMatch(File('pubspec.yaml').readAsStringSync());
      expect(m, isNotNull);
      expect(toolVersion, m!.group(1));
      expect(scannerVersion, toolVersion);
    });
  });

  group('(5) hash robustness', () {
    test(
        'interpolation of different locals hashes differently; renaming is still invariant',
        () {
      expect(
        hashOf("String f(int a, int b) => 'v \$a';"),
        isNot(hashOf("String f(int a, int b) => 'v \$b';")),
      );
      expect(
        hashOf("String f(int a, int b) => 'v \$a';"),
        hashOf("String g(int q, int r) => 'v \$q';"),
      );
      expect(
        hashOf("String f(int a) => 'v \${a + 1}';"),
        isNot(hashOf("String f(int a) => 'v \${a + 2}';")),
      );
      // abstract (struct) hash and plain strings are unchanged
      expect(
        structHash(
          normalizeSource("String f(int a, int b) => 'v \$a';").tokens,
        ),
        structHash(
          normalizeSource("String f(int a, int b) => 'v \$b';").tokens,
        ),
      );
    });

    test('exactHash / winnow clamp', () {
      final u = normalizeSource('int f(int a) => a + 1;');
      final n = u.tokens.length;
      expect(exactHash(u.tokens, 0, n + 5), exactHash(u.tokens));
      expect(exactHash(u.tokens, -3, 2), exactHash(u.tokens, 0, 2));
      expect(
        exactHash(u.tokens, n + 3, n + 9),
        exactHash(const <CanonToken>[]),
      );
      expect(() => winnow(u.tokens, k: 0, w: 0), returnsNormally);
      expect(() => winnow(u.tokens, k: -1, w: -2), returnsNormally);
    });

    test(
        'occurrenceFingerprints keeps identical-shape occurrences apart, first stays plain',
        () {
      Finding mk(int line) => Finding(
            kind: 'k',
            ruleId: 'r',
            file: 'a.dart',
            range:
                Range(startLine: line, startCol: 1, endLine: line, endCol: 5),
            severity: 'info',
            message: 'm',
            snippet: 's',
            hash: 'h',
          );
      final fs = <Finding>[mk(9), mk(2)];
      final k = occurrenceFingerprints(fs);
      expect(k[1], fs[1].fingerprint);
      expect(k[0], '${fs[0].fingerprint}#2');
      expect(k.toSet(), hasLength(2));
    });
  });

  group('(5) repeated holes guard', () {
    test('same hole twice must capture identical text', () async {
      final m = CatalogMatcher(await _catalog());
      String? fixOf(String src) {
        final fs = m
            .scanSource(src, 'lib/t.dart')
            .where((f) => f.ruleId.startsWith('list.lastOrNull'));
        return fs.isEmpty ? null : fs.first.fix?.edits.first.newText;
      }

      expect(
        fixOf('int? f(List<int> a) => a.isNotEmpty ? a.last : null;\n'),
        isNotNull,
      );
      expect(
        fixOf(
          'int? f(List<int> a, List<int> b) => a.isNotEmpty ? b.last : null;\n',
        ),
        isNull,
      );
    });
  });

  group('(6) FixRunner per-fix rollback', () {
    test('one fix that breaks parsing is dropped alone, the rest applies',
        () async {
      final d = Directory.systemTemp.createTempSync('bs_fix');
      addTearDown(() => d.deleteSync(recursive: true));
      const text =
          'String a(String? x) => x ?? \'\';\nString b(String? y) => y ?? \'\';\n';
      File(p.join(d.path, 'a.dart')).writeAsStringSync(text);
      final good = finding('a.dart', text, "x ?? ''", 'x.orEmpty');
      final bad = finding('a.dart', text, "y ?? ''", 'y.orEmpty(');
      final r = await FixRunner().run(
        root: d.path,
        findings: <Map<String, dynamic>>[good, bad],
        maxSafety: 'safe',
      );
      expect(r.appliedCount, 1);
      expect(r.skipped.single.reason, contains('rolled back this fix only'));
      final out = File(p.join(d.path, 'a.dart')).readAsStringSync();
      expect(out, contains('x.orEmpty'));
      expect(out, contains("y ?? ''"));
    });
  });

  group('S2-2 symlink-safe writes in provenance', () {
    test(
      'comments strip skips a symlinked target and writes elsewhere safely',
      () {
        final d = Directory.systemTemp.createTempSync('bs_sec');
        addTearDown(() => d.deleteSync(recursive: true));
        final outside = Directory(p.join(d.path, 'out'))..createSync();
        final root = Directory(p.join(d.path, 'proj'))..createSync();
        File(p.join(outside.path, 'real.dart'))
            .writeAsStringSync('// saropa_scan: x\nvoid main() {}\n');
        Link(p.join(root.path, 'l.dart'))
            .createSync(p.join(outside.path, 'real.dart'));
        stripCommentsInTree(root.path);
        expect(
          File(p.join(outside.path, 'real.dart')).readAsStringSync(),
          contains('saropa_scan'),
        );
      },
    );

    test('manifest writer refuses a symlinked .saropa/scan', () {
      final d = Directory.systemTemp.createTempSync('bs_sec2');
      addTearDown(() => d.deleteSync(recursive: true));
      final outside = Directory(p.join(d.path, 'out'))..createSync();
      final root = Directory(p.join(d.path, 'proj'))..createSync();
      Link(p.join(root.path, '.saropa', 'scan'))
          .createSync(outside.path, recursive: true);
      expect(
        () => writeManifest(root.path, <String, dynamic>{'runId': 'r1'}),
        throwsA(isA<FileSystemException>()),
      );
      expect(outside.listSync(), isEmpty);
    });
  });
}

Future<List<CatalogEntry>> _catalog() async =>
    loadCatalog(await defaultCatalogDir());
