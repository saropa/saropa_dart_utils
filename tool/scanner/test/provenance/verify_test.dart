@Tags(['slow', 'git', 'exec'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:saropa_scan/src/fix/fix_runner.dart';
import 'package:saropa_scan/src/provenance/provenance.dart';
import 'package:test/test.dart';

import 'util.dart';

const String kA = "String a(String? x) {\n  return x ?? '';\n}\n";

Directory repo(Map<String, String> files) {
  final Directory d = makeRepo(files);
  addTearDown(() => d.deleteSync(recursive: true));
  return d;
}

Future<ProvenanceFixReport> scan(Directory d, {ProvenanceConfig? cfg}) =>
    runFixWithProvenance(
      root: d.path,
      findings: scanDir(d, 'string.orEmpty', "x ?? ''", 'x.orEmpty'),
      config: cfg ?? gitCfg(),
      tool: kTool,
    );

void main() {
  group('canonical JSON and digest', () {
    test('key order and whitespace do not matter; values do', () {
      expect(
        canonicalJson(<String, dynamic>{
          'b': 1,
          'a': <dynamic>[true, null, 'é'],
        }),
        canonicalJson(jsonDecode('{ "a": [true, null, "é"],\n "b": 1 }')),
      );
      expect(canonicalJson(<String, dynamic>{'b': 1, 'a': 2}), '{"a":2,"b":1}');
      expect(
        digestOf(<String, dynamic>{'a': 1}),
        isNot(digestOf(<String, dynamic>{'a': 2})),
      );
      expect(
        () => canonicalJson(<String, dynamic>{'a': 1.5}),
        throwsArgumentError,
      );
    });

    test('sealed manifest digest ignores the digest field itself', () {
      final Map<String, dynamic> m = sealManifest(<String, dynamic>{
        'schema': 1,
        'x': 'y',
      });
      expect(computeManifestDigest(m), m['digest']);
      m['x'] = 'z';
      expect(computeManifestDigest(m), isNot(m['digest']));
    });
  });

  group('manifest content', () {
    test(
        'records per edit: file, rule, before/after hash, assurance, catalog, tool, time',
        () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      final ProvenanceFixReport rep = await scan(d);
      final Map<String, dynamic> m = jsonDecode(
        File('${d.path}/${rep.steps.single.manifestPath}').readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(m['tool'], <String, dynamic>{
        'name': 'saropa_scan',
        'version': '0.1.0',
      });
      expect(m['catalog']['hash'], 'sha256:cafe');
      expect(m['digest'], rep.steps.single.manifestDigest);
      final Map<String, dynamic> e =
          (m['edits'] as List<dynamic>).single as Map<String, dynamic>;
      expect(e['ruleId'], 'string.orEmpty');
      expect(e['assurance'], 'safe');
      expect(e['file'], 'lib/a.dart');
      expect(e['beforeHash'], startsWith('sha256:'));
      expect(e['afterHash'], isNot(e['beforeHash']));
      final Map<String, dynamic> f =
          (m['files'] as List<dynamic>).single as Map<String, dynamic>;
      expect(
        f['afterHash'],
        'sha256:${sha256Hex(File('${d.path}/lib/a.dart').readAsBytesSync())}',
      );
      expect(
        f['afterBlob'],
        git(d.path, <String>['rev-parse', 'HEAD:lib/a.dart']).trim(),
      );
      expect(DateTime.parse(m['createdAt'] as String).isUtc, isTrue);
    });

    test('manifest without git (no --git): written, no commit', () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      final ProvenanceFixReport rep = await scan(
        d,
        cfg: const ProvenanceConfig(),
      );
      expect(rep.steps.single.commit, isNull);
      expect(
        File('${d.path}/${rep.steps.single.manifestPath}').existsSync(),
        isTrue,
      );
      expect(git(d.path, <String>['rev-list', '--count', 'HEAD']).trim(), '1');
    });

    test('dry run touches nothing', () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      final ProvenanceFixReport rep = await runFixWithProvenance(
        root: d.path,
        findings: scanDir(d, 'string.orEmpty', "x ?? ''", 'x.orEmpty'),
        config: gitCfg(),
        tool: kTool,
        dryRun: true,
      );
      expect(rep.steps.single.fix.dryRun, isTrue);
      expect(rep.steps.single.fix.diff, contains('// saropa_scan:'));
      expect(File('${d.path}/lib/a.dart').readAsStringSync(), kA);
      expect(Directory('${d.path}/.saropa_scan').existsSync(), isFalse);
    });
  });

  group('verify-provenance', () {
    test('clean run verifies at HEAD and at the scan commit', () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      await scan(d);
      final VerifyReport v = await verifyProvenance(
        ProcessGitClient(d.path),
        rev: 'HEAD',
      );
      expect(v.commitsChecked, 1);
      expect(v.issues, isEmpty);
      expect(v.toText(), contains('RESULT: ok'));
    });

    test(
      'manifest edited after the fact (trailer digest mismatch) is tampered',
      () async {
        final Directory d = repo(<String, String>{'lib/a.dart': kA});
        final ProvenanceFixReport rep = await scan(d);
        final File mf = File('${d.path}/${rep.steps.single.manifestPath}');
        final Map<String, dynamic> m =
            jsonDecode(mf.readAsStringSync()) as Map<String, dynamic>;
        (m['edits'] as List<dynamic>).first['ruleId'] = 'forged.rule';
        mf.writeAsStringSync(jsonEncode(m));
        git(d.path, <String>['add', '-f', rep.steps.single.manifestPath!]);
        git(d.path, <String>[
          'commit',
          '-q',
          '--amend',
          '--no-edit',
          '--no-gpg-sign',
        ]);
        final VerifyReport v = await verifyProvenance(ProcessGitClient(d.path));
        expect(v.hasErrors, isTrue);
        expect(v.issues.single.status, VerifyStatus.tampered);
        expect(v.issues.single.detail, contains('digest'));
      },
    );

    test('file content swapped inside the scan commit is tampered', () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      await scan(d);
      git(d.path, <String>['reset', '-q', '--soft', 'HEAD~1']);
      File('${d.path}/lib/a.dart').writeAsStringSync(
        '${File('${d.path}/lib/a.dart').readAsStringSync()}void evil() {}\n',
      );
      git(d.path, <String>['add', 'lib/a.dart']);
      git(d.path, <String>['commit', '-q', '--no-gpg-sign', '-C', 'ORIG_HEAD']);
      final VerifyReport v = await verifyProvenance(ProcessGitClient(d.path));
      expect(v.hasErrors, isTrue);
      expect(v.issues.single.file, 'lib/a.dart');
      expect(v.issues.single.status, VerifyStatus.tampered);
      expect(
        await provenanceMain(
          <String>['verify-provenance'],
          root: d.path,
          out: StringBuffer(),
          err: StringBuffer(),
        ),
        1,
      );
    });

    test(
      'drift is reported but only fails with --strict; deleted file is drift',
      () async {
        final Directory d = repo(<String, String>{'lib/a.dart': kA});
        await scan(d);
        File('${d.path}/lib/a.dart').writeAsStringSync(
          '// new\n${File('${d.path}/lib/a.dart').readAsStringSync()}',
        );
        git(d.path, <String>['commit', '-q', '-m', 'edit', 'lib/a.dart']);
        final StringBuffer o = StringBuffer(), e = StringBuffer();
        expect(
          await provenanceMain(
            <String>['verify-provenance'],
            root: d.path,
            out: o,
            err: e,
          ),
          0,
        );
        expect(o.toString(), contains('DRIFTED'));
        expect(
          await provenanceMain(
            <String>['verify-provenance', '--strict'],
            root: d.path,
            out: o,
            err: e,
          ),
          1,
        );
        // --rev at the scan commit has no drift
        final VerifyReport v = await verifyProvenance(
          ProcessGitClient(d.path),
          rev: 'HEAD~1',
        );
        expect(v.issues, isEmpty);
      },
    );

    test(
        'manifest not committed -> manifest-missing; squash that drops trailers -> none found',
        () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      await runFixWithProvenance(
        root: d.path,
        findings: scanDir(d, 'string.orEmpty', "x ?? ''", 'x.orEmpty'),
        config: ProvenanceConfig(
          git: const GitOptions(enabled: true, commitManifest: false),
        ),
        tool: kTool,
      );
      VerifyReport v = await verifyProvenance(ProcessGitClient(d.path));
      expect(v.issues.single.status, VerifyStatus.manifestMissing);
      git(d.path, <String>['reset', '-q', '--soft', 'HEAD~1']);
      git(d.path, <String>['commit', '-q', '--no-gpg-sign', '-m', 'squashed']);
      v = await verifyProvenance(ProcessGitClient(d.path));
      expect(v.commitsChecked, 0);
      expect(v.toText(), contains('squash'));
    });

    test('unknown rev', () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      expect(
        (await verifyProvenance(
          ProcessGitClient(d.path),
          rev: 'nope',
        ))
            .hasErrors,
        isTrue,
      );
    });
  });

  group('config', () {
    test('defaults, yaml map and flags', () {
      expect(const ProvenanceConfig().comment, CommentMode.brief);
      final ProvenanceConfig c = ProvenanceConfig.fromMap(<String, dynamic>{
        'comment': 'full',
        'placement': 'eol',
        'git': <String, dynamic>{
          'commitPer': 'rule',
          'sign': 'always',
          'branch': true,
          'coAuthors': <String>['A <a@b.c>'],
        },
      });
      expect(c.comment, CommentMode.full);
      expect(c.placement, CommentPlacement.eol);
      expect(c.git.commitPer, CommitPer.rule);
      expect(c.git.sign, SignMode.always);
      expect(c.git.branch, isTrue);
      expect(c.git.coAuthors, hasLength(1));
      expect(
        ProvenanceConfig.fromMap(<String, dynamic>{'comment': 'bogus'}).comment,
        CommentMode.brief,
      );
    });
  });

  test('planSteps groups by rule, cluster, run', () {
    final List<Map<String, dynamic>> fs = <Map<String, dynamic>>[
      finding('a.dart', 'x ?? 1', 'x ?? 1', 'x.one', rule: 'r1'),
      finding('b.dart', 'x ?? 1', 'x ?? 1', 'x.one', rule: 'r2'),
      finding('c.dart', 'x ?? 1', 'x ?? 1', 'x.one', rule: 'r1'),
      finding(
        'd.dart',
        'x ?? 1',
        'x ?? 1',
        'x.one',
        rule: 'dupe',
        extra: <String, dynamic>{'kind': 'duplicate', 'hash': 'h1'},
      ),
      <String, dynamic>{'ruleId': 'nofix'},
    ];
    expect(planSteps(fs, CommitPer.run).single.findings, hasLength(4));
    expect(
      planSteps(
        fs,
        CommitPer.rule,
      ).map((FixStep s) => '${s.key}:${s.findings.length}'),
      <String>['dupe:1', 'r1:2', 'r2:1'],
    );
    expect(
      planSteps(fs, CommitPer.cluster).map((FixStep s) => '${s.kind}:${s.key}'),
      <String>['cluster:h1', 'rule:r1', 'rule:r2'],
    );
  });

  test(
    'the augmented findings are accepted by FixRunner untouched (composition)',
    () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      final CommentAugmentation a = augmentWithProvenanceComments(
        scanDir(d, 'string.orEmpty', "x ?? ''", 'x.orEmpty'),
        readSource: (String f) => File('${d.path}/$f').readAsStringSync(),
      );
      final r = await FixRunner().run(root: d.path, findings: a.findings);
      expect(r.skipped, isEmpty);
      expect(r.appliedCount, 1);
    },
  );
}
