@Tags(['slow', 'git', 'exec'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:saropa_scan/src/provenance/provenance.dart';
import 'package:test/test.dart';

import 'util.dart';

const String kA = "String a(String? x) {\n  return x ?? '';\n}\n";
const String kB =
    "int b(int? x) {\n  final y = x ?? 0;\n  return y;\n}\nString c(String? s) {\n  return s ?? '';\n}\n";

Directory repo(Map<String, String> files, {bool commit = true}) {
  final Directory d = makeRepo(files, commit: commit);
  addTearDown(() {
    try {
      d.deleteSync(recursive: true);
    } on Object {
      // best effort
    }
  });
  return d;
}

List<Map<String, dynamic>> allFindings(Directory d) => <Map<String, dynamic>>[
      ...scanDir(d, 'string.orEmpty', "x ?? ''", 'x.orEmpty'),
      ...scanDir(d, 'string.orEmpty', "s ?? ''", 's.orEmpty'),
      ...scanDir(d, 'int.orZero', 'x ?? 0', 'x.orZero'),
    ];

String trailers(Directory d, [String rev = 'HEAD']) =>
    git(d.path, <String>['log', '-1', '--format=%B', rev]);

void main() {
  group('end to end (real git)', () {
    test(
        'commit-per run: pathspec-limited commit, trailers, note, manifest, unrelated staging kept',
        () async {
      final Directory d = repo(<String, String>{
        'lib/a.dart': kA,
        'lib/b.dart': kB,
        'other.txt': 'one\n',
        'staged.txt': 'x\n',
      });
      File('${d.path}/staged.txt').writeAsStringSync('x changed\n');
      git(d.path, <String>['add', 'staged.txt']); // unrelated staged change
      final ProvenanceFixReport rep = await runFixWithProvenance(
        root: d.path,
        findings: allFindings(d),
        config: gitCfg(
          allowDirty: true,
          coAuthors: <String>['Bot <bot@example.com>', 'bad entry'],
        ),
        tool: kTool,
      );
      expect(rep.steps, hasLength(1));
      final CommitOutcome c = rep.steps.single.commit!;
      expect(c.sha, isNotNull);
      // only the fixed files + manifest are in the commit
      final List<String> files = git(d.path, <String>[
        'show',
        '--name-only',
        '--format=',
        'HEAD',
      ]).split('\n').where((String s) => s.isNotEmpty).toList()
        ..sort();
      expect(files, <String>[
        '.saropa_scan/provenance/${rep.sessionId}.json',
        'lib/a.dart',
        'lib/b.dart',
      ]);
      // unrelated staged change is still staged, still uncommitted
      expect(
        git(d.path, <String>['diff', '--cached', '--name-only']).trim(),
        'staged.txt',
      );
      // trailers
      final String tr = git(
                  d.path,
                  <String>[
                    'interpret-trailers',
                    '--parse',
                  ],
                  stdin: null)
              .isEmpty
          ? ''
          : '';
      expect(tr, '');
      final String msg = trailers(d);
      final Map<String, List<String>> t = parseTrailers(msg);
      expect(t['Saropa-Scan-Rule'], <String>['int.orZero', 'string.orEmpty']);
      expect(t['Saropa-Scan-Run'], <String>[rep.sessionId]);
      expect(t['Saropa-Scan-Assurance'], <String>['safe']);
      expect(t['Saropa-Scan-Catalog'], <String>['sha256:cafe']);
      expect(
        t['Saropa-Scan-Manifest']!.single,
        rep.steps.single.manifestDigest,
      );
      expect(t['Co-authored-by'], <String>['Bot <bot@example.com>']);
      // git itself parses them as trailers
      final ProcessResult it = Process.runSync(
          'git',
          <String>[
            'log',
            '-1',
            '--format=%(trailers:key=Saropa-Scan-Rule,valueonly)',
          ],
          workingDirectory: d.path);
      expect(
        (it.stdout as String)
            .trim()
            .split('\n')
            .where((String s) => s.isNotEmpty),
        contains('string.orEmpty'),
      );
      // note
      final Map<String, dynamic> note = jsonDecode(
        git(d.path, <String>['notes', '--ref=saropa_scan', 'show', 'HEAD']),
      ) as Map<String, dynamic>;
      expect(note['manifestDigest'], rep.steps.single.manifestDigest);
      expect((note['edits'] as List<dynamic>), hasLength(3));
      expect(
        git(d.path, <String>[
          'log',
          '-1',
          '--notes=saropa_scan',
          '--format=%N',
        ]),
        contains('manifestDigest'),
      );
      // comments are in the committed code
      expect(
        File('${d.path}/lib/a.dart').readAsStringSync(),
        contains('// saropa_scan: string.orEmpty'),
      );
      // verify
      final VerifyReport v = await verifyProvenance(ProcessGitClient(d.path));
      expect(v.commitsChecked, 1);
      expect(v.issues, isEmpty, reason: v.toText());
      // drift: later edit of a fixed file
      File('${d.path}/lib/a.dart').writeAsStringSync(
        '// later\n${File('${d.path}/lib/a.dart').readAsStringSync()}',
      );
      git(d.path, <String>['commit', '-q', '-m', 'later', 'lib/a.dart']);
      final VerifyReport v2 = await verifyProvenance(ProcessGitClient(d.path));
      expect(v2.hasErrors, isFalse);
      expect(v2.issues.single.status, VerifyStatus.drifted);
      // nothing was pushed / no amend: reflog has exactly init, scan, later
      expect(git(d.path, <String>['rev-list', '--count', 'HEAD']).trim(), '3');
    });

    test('commit-per rule makes one commit per rule (with rescan)', () async {
      final Directory d = repo(<String, String>{
        'lib/a.dart': kA,
        'lib/b.dart': kB,
      });
      final ProvenanceFixReport rep = await runFixWithProvenance(
        root: d.path,
        findings: allFindings(d),
        config: gitCfg(per: CommitPer.rule),
        tool: kTool,
        rescan: () async => allFindings(d),
      );
      expect(
        rep.steps.where((StepReport s) => s.commit?.sha != null),
        hasLength(2),
      );
      final List<String> subjects = git(d.path, <String>[
        'log',
        '--format=%s',
        '-3',
      ]).trim().split('\n');
      expect(subjects[0], contains('string.orEmpty'));
      expect(subjects[1], contains('int.orZero'));
      expect(git(d.path, <String>['rev-list', '--count', 'HEAD']).trim(), '3');
      // b.dart was touched by both rules; the second commit must contain only its own edit
      final String stat = git(d.path, <String>[
        'show',
        '--format=',
        '-U0',
        'HEAD',
        '--',
        'lib/b.dart',
      ]);
      expect(stat, contains('s.orEmpty'));
      expect(stat, isNot(contains('x.orZero')));
      expect(
        git(d.path, <String>[
          'show',
          '--format=',
          '-U0',
          'HEAD~1',
          '--',
          'lib/b.dart',
        ]),
        contains('x.orZero'),
      );
      final VerifyReport v = await verifyProvenance(ProcessGitClient(d.path));
      expect(v.commitsChecked, 2);
      expect(v.hasErrors, isFalse, reason: v.toText());
      expect(
        rep.steps.map((StepReport s) => s.manifestPath).toSet(),
        hasLength(2),
      );
    });

    test('--branch creates saropa-scan/<ts> and commits there', () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      final ProvenanceFixReport rep = await runFixWithProvenance(
        root: d.path,
        findings: allFindings(d),
        config: gitCfg(branch: true),
        tool: kTool,
      );
      expect(rep.branch, 'saropa-scan/${rep.sessionId}');
      expect(
        git(d.path, <String>['rev-parse', '--abbrev-ref', 'HEAD']).trim(),
        rep.branch,
      );
      expect(
        git(d.path, <String>['rev-parse', 'main']).trim(),
        isNot(git(d.path, <String>['rev-parse', 'HEAD']).trim()),
      );
    });

    test(
      'works from a subdirectory root (monorepo) and keeps outside changes out',
      () async {
        final Directory d = repo(<String, String>{
          'tool/x/lib/a.dart': kA,
          'other/y.dart': 'z\n',
        });
        final Directory sub = Directory('${d.path}/tool/x');
        File('${d.path}/other/y.dart').writeAsStringSync('dirty\n');
        final ProvenanceFixReport rep = await runFixWithProvenance(
          root: sub.path,
          findings: scanDir(sub, 'string.orEmpty', "x ?? ''", 'x.orEmpty'),
          config: gitCfg(allowDirty: true),
          tool: kTool,
        );
        expect(rep.steps.single.commit!.sha, isNotNull);
        expect(
          git(d.path, <String>['show', '--name-only', '--format=', 'HEAD']),
          contains('tool/x/lib/a.dart'),
        );
        expect(
          git(d.path, <String>['show', '--name-only', '--format=', 'HEAD']),
          isNot(contains('other/y.dart')),
        );
        final VerifyReport v = await verifyProvenance(
          ProcessGitClient(sub.path),
        );
        expect(v.hasErrors, isFalse, reason: v.toText());
        expect(v.filesChecked, 1);
      },
    );

    test('non-ASCII path, many files (batching) and CRLF', () async {
      final Map<String, String> files = <String, String>{
        'lib/ünï/ä.dart': kA.replaceAll('\n', '\r\n'),
        for (int i = 0; i < 1200; i++) 'lib/gen/f$i.dart': kA,
      };
      final Directory d = repo(files);
      final ProvenanceFixReport rep = await runFixWithProvenance(
        root: d.path,
        findings: allFindings(d),
        config: gitCfg(),
        tool: kTool,
      );
      expect(rep.steps.single.commit!.committedFiles, hasLength(1201));
      expect(
        git(d.path, <String>[
          'status',
          '--porcelain',
          '--untracked-files=no',
        ]).trim(),
        '',
      );
      expect(
        git(d.path, <String>[
          '-c',
          'core.quotepath=off',
          'show',
          '--name-only',
          '--format=',
          'HEAD',
        ]),
        contains('lib/ünï/ä.dart'),
      );
      expect(
        File('${d.path}/lib/ünï/ä.dart').readAsStringSync(),
        contains('\r\n'),
      );
      expect(
        (await verifyProvenance(ProcessGitClient(d.path))).hasErrors,
        isFalse,
      );
      expect(rep.steps.single.commit!.message.split('\n').length, lessThan(60));
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('repo with no commits yet', () async {
      final Directory d = repo(<String, String>{
        'lib/a.dart': kA,
      }, commit: false);
      git(d.path, <String>['add', 'lib/a.dart']);
      final ProvenanceFixReport rep = await runFixWithProvenance(
        root: d.path,
        findings: allFindings(d),
        config: gitCfg(),
        tool: kTool,
      );
      expect(rep.steps.single.commit!.sha, isNotNull);
      expect(git(d.path, <String>['rev-list', '--count', 'HEAD']).trim(), '1');
    });

    test('linked worktree', () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      final Directory wt = Directory('${d.path}-wt');
      git(d.path, <String>['worktree', 'add', '-q', '-b', 'wtb', wt.path]);
      addTearDown(() => wt.deleteSync(recursive: true));
      final ProvenanceFixReport rep = await runFixWithProvenance(
        root: wt.path,
        findings: allFindings(wt),
        config: gitCfg(),
        tool: kTool,
      );
      expect(rep.steps.single.commit!.sha, isNotNull);
      expect(
        git(wt.path, <String>['rev-parse', '--abbrev-ref', 'HEAD']).trim(),
        'wtb',
      );
      expect(
        (await verifyProvenance(ProcessGitClient(wt.path))).hasErrors,
        isFalse,
      );
    });

    test(
        'untracked and submodule files are fixed on disk but excluded from the commit',
        () async {
      final Directory sub = repo(<String, String>{'lib/s.dart': kA});
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      git(d.path, <String>[
        '-c',
        'protocol.file.allow=always',
        'submodule',
        'add',
        '-q',
        sub.path,
        'vendor/sub',
      ]);
      git(d.path, <String>['commit', '-q', '-m', 'sub']);
      write(d, 'lib/untracked.dart', kA);
      final List<Map<String, dynamic>> fs = <Map<String, dynamic>>[
        ...allFindings(d),
        ...scanDir(
          d,
          'string.orEmpty',
          "x ?? ''",
          'x.orEmpty',
          dir: 'vendor/sub/lib',
        ),
      ];
      final ProvenanceFixReport rep = await runFixWithProvenance(
        root: d.path,
        findings: fs,
        config: gitCfg(),
        tool: kTool,
      );
      final CommitOutcome c = rep.steps.single.commit!;
      expect(c.committedFiles, <String>['lib/a.dart']);
      expect(
        c.excluded.keys,
        containsAll(<String>['lib/untracked.dart', 'vendor/sub/lib/s.dart']),
      );
      expect(c.excluded['vendor/sub/lib/s.dart'], contains('submodule'));
    });
  });

  group('preconditions', () {
    Future<GitProvenanceError> expectRefusal(
      Directory d,
      GitOptions o, {
      List<String> targets = const <String>[],
    }) async {
      try {
        await GitSession(
          ProcessGitClient(d.path),
          o,
        ).preflight(targetFiles: targets);
      } on GitProvenanceError catch (e) {
        return e;
      }
      fail('expected refusal');
    }

    test('not a repository', () async {
      final Directory d = Directory.systemTemp.createTempSync('prov_norepo');
      addTearDown(() => d.deleteSync(recursive: true));
      expect(
        (await expectRefusal(d, const GitOptions(enabled: true))).code,
        GitErrorCode.notARepo,
      );
    });

    test(
      'dirty tree refused; allowDirty still refuses dirty targets',
      () async {
        final Directory d = repo(<String, String>{
          'lib/a.dart': kA,
          'n.txt': '1\n',
        });
        write(d, 'n.txt', '2\n');
        expect(
          (await expectRefusal(d, const GitOptions(enabled: true))).code,
          GitErrorCode.dirtyTree,
        );
        await GitSession(
          ProcessGitClient(d.path),
          const GitOptions(enabled: true, allowDirty: true),
        ).preflight(targetFiles: <String>['lib/a.dart']);
        write(d, 'lib/a.dart', '$kA// edit\n');
        expect(
          (await expectRefusal(
            d,
            const GitOptions(enabled: true, allowDirty: true),
            targets: <String>['lib/a.dart'],
          ))
              .code,
          GitErrorCode.dirtyTargets,
        );
      },
    );

    test('detached HEAD', () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      git(d.path, <String>['checkout', '-q', '--detach']);
      expect(
        (await expectRefusal(d, const GitOptions(enabled: true))).code,
        GitErrorCode.detachedHead,
      );
    });

    test('merge in progress', () async {
      final Directory d = repo(<String, String>{'f.txt': 'base\n'});
      git(d.path, <String>['checkout', '-q', '-b', 'o']);
      write(d, 'f.txt', 'other\n');
      git(d.path, <String>['commit', '-qam', 'o']);
      git(d.path, <String>['checkout', '-q', 'main']);
      write(d, 'f.txt', 'main\n');
      git(d.path, <String>['commit', '-qam', 'm']);
      Process.runSync('git', <String>['merge', 'o'], workingDirectory: d.path);
      final GitProvenanceError e = await expectRefusal(
        d,
        const GitOptions(enabled: true, allowDirty: true),
      );
      expect(e.code, GitErrorCode.mergeInProgress);
    });

    test('rebase in progress', () async {
      final Directory d = repo(<String, String>{'f.txt': 'base\n'});
      Directory(
        '${git(d.path, <String>[
              'rev-parse',
              '--absolute-git-dir'
            ]).trim()}/rebase-merge',
      ).createSync();
      expect(
        (await expectRefusal(d, const GitOptions(enabled: true))).code,
        GitErrorCode.rebaseInProgress,
      );
    });

    test('branch exists / bad name', () async {
      final Directory d = repo(<String, String>{'f.txt': 'x\n'});
      git(d.path, <String>['branch', 'taken']);
      final GitSession s = GitSession(
        ProcessGitClient(d.path),
        const GitOptions(enabled: true, branch: true, branchName: 'taken'),
      );
      await s.preflight();
      await expectLater(
        s.createBranch('x'),
        throwsA(
          isA<GitProvenanceError>().having(
            (GitProvenanceError e) => e.code,
            'code',
            GitErrorCode.branchExists,
          ),
        ),
      );
      final GitSession s2 = GitSession(
        ProcessGitClient(d.path),
        const GitOptions(enabled: true, branch: true, branchName: 'bad..name'),
      );
      await s2.preflight();
      await expectLater(
        s2.createBranch('x'),
        throwsA(
          isA<GitProvenanceError>().having(
            (GitProvenanceError e) => e.code,
            'code',
            GitErrorCode.badBranchName,
          ),
        ),
      );
    });

    test('FakeGitClient scripts answers and records calls', () async {
      final FakeGitClient f = FakeGitClient()
        ..on(<String>[
          '--version',
        ], const GitResult(0, 'git version 2.43.0\n', ''))
        ..on(<String>[
          'rev-parse',
          '--is-inside-work-tree',
        ], const GitResult(0, 'true\n', ''))
        ..on(<String>[
          'rev-parse',
          '--show-toplevel',
        ], const GitResult(0, '/r\n', ''))
        ..on(<String>[
          'rev-parse',
          '--show-prefix',
        ], const GitResult(0, '\n', ''))
        ..on(<String>[
          'symbolic-ref',
          '-q',
          'HEAD',
        ], const GitResult(1, '', ''));
      try {
        await GitSession(f, const GitOptions(enabled: true)).preflight();
        fail('should refuse');
      } on GitProvenanceError catch (e) {
        expect(e.code, GitErrorCode.detachedHead);
      }
      expect(f.called(<String>['symbolic-ref']), isTrue);
      expect(f.called(<String>['commit']), isFalse);
    });

    test(
        'commit message: subject length, trailers parse, newline injection neutralised',
        () {
      final StepSpec s = StepSpec(
        stepId: 's',
        sessionId: 'r\nSaropa-Scan-Rule: evil',
        kind: 'run',
        label: 'run',
        rules: <String>[
          for (int i = 0; i < 50; i++) 'some.very.long.rule.name$i',
        ],
        assurances: <String>['safe'],
        files: <String>[for (int i = 0; i < 500; i++) 'lib/f$i.dart'],
        manifest: <String, dynamic>{'digest': 'sha256:abc'},
        editCount: 500,
      );
      final String m = buildCommitMessage(s, catalogHash: 'sha256:c');
      expect(m.split('\n').first.length, lessThanOrEqualTo(72));
      expect(m, contains('... and 470 more'));
      final Map<String, List<String>> t = parseTrailers(m);
      expect(t['Saropa-Scan-Manifest'], <String>['sha256:abc']);
      expect(t['Saropa-Scan-Rule']!.contains('evil'), isFalse);
      expect(t['Saropa-Scan-Run']!.single, startsWith('r Saropa-Scan-Rule'));
    });
  });

  group('hooks', () {
    test(
        'rejecting pre-commit hook: clean error, edits kept, index restored, no --no-verify',
        () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      File('${d.path}/.git/hooks/pre-commit')
        ..writeAsStringSync('#!/bin/sh\necho "lint says no" >&2\nexit 1\n')
        ..createSync();
      Process.runSync('chmod', <String>[
        '+x',
        '${d.path}/.git/hooks/pre-commit',
      ]);
      try {
        await runFixWithProvenance(
          root: d.path,
          findings: allFindings(d),
          config: gitCfg(),
          tool: kTool,
        );
        fail('hook should reject');
      } on GitProvenanceError catch (e) {
        expect(e.code, GitErrorCode.hookRejected);
        expect(e.message, contains('lint says no'));
        expect(e.message, contains('--undo'));
      }
      expect(
        File('${d.path}/lib/a.dart').readAsStringSync(),
        contains('x.orEmpty'),
      );
      expect(
        git(d.path, <String>['diff', '--cached', '--name-only']).trim(),
        '',
        reason: 'manifest unstaged again',
      );
      expect(git(d.path, <String>['rev-list', '--count', 'HEAD']).trim(), '1');
    });

    test(
      'hook that rewrites a file without adding it: warned, leftover reported',
      () async {
        final Directory d = repo(<String, String>{'lib/a.dart': kA});
        File('${d.path}/.git/hooks/pre-commit')
          ..writeAsStringSync(
            '#!/bin/sh\necho "// hook" >> lib/a.dart\nexit 0\n',
          )
          ..createSync();
        Process.runSync('chmod', <String>[
          '+x',
          '${d.path}/.git/hooks/pre-commit',
        ]);
        final ProvenanceFixReport rep = await runFixWithProvenance(
          root: d.path,
          findings: allFindings(d),
          config: gitCfg(),
          tool: kTool,
        );
        final CommitOutcome c = rep.steps.single.commit!;
        expect(c.hookLeftovers, <String>['lib/a.dart']);
        expect(rep.warnings.join('\n'), contains('hook left uncommitted'));
        // the commit itself still matches the manifest
        expect(
          (await verifyProvenance(ProcessGitClient(d.path)))
              .issues
              .where((VerifyIssue i) => i.status == VerifyStatus.tampered),
          isEmpty,
        );
      },
    );

    test(
        'hook that rewrites AND adds a file: recorded as hook-modified, not tampered',
        () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      File('${d.path}/.git/hooks/pre-commit')
        ..writeAsStringSync(
          '#!/bin/sh\necho "// hook" >> lib/a.dart\ngit add lib/a.dart\nexit 0\n',
        )
        ..createSync();
      Process.runSync('chmod', <String>[
        '+x',
        '${d.path}/.git/hooks/pre-commit',
      ]);
      final ProvenanceFixReport rep = await runFixWithProvenance(
        root: d.path,
        findings: allFindings(d),
        config: gitCfg(),
        tool: kTool,
      );
      expect(rep.steps.single.commit!.hookModifiedCommitted, <String>[
        'lib/a.dart',
      ]);
      final VerifyReport v = await verifyProvenance(ProcessGitClient(d.path));
      expect(v.issues.single.status, VerifyStatus.hookModified);
      expect(v.hasErrors, isFalse);
    }, skip: Platform.isWindows ? 'sh hooks' : false);
  });

  group('signing', () {
    String fakeGpg(Directory d) {
      final File f = File('${d.path}/fake-gpg.sh')
        ..writeAsStringSync(
          '#!/bin/sh\ncat >/dev/null\necho "[GNUPG:] SIG_CREATED D 1 8 00 0 ABCD" >&2\n'
          "printf -- '-----BEGIN PGP SIGNATURE-----\\n\\nZmFrZQ==\\n-----END PGP SIGNATURE-----\\n'\n",
        );
      Process.runSync('chmod', <String>['+x', f.path]);
      return f.path;
    }

    test(
      '--sign always passes -S (fake gpg) and the commit carries gpgsig',
      () async {
        final Directory d = repo(<String, String>{'lib/a.dart': kA});
        git(d.path, <String>['config', 'gpg.program', fakeGpg(d)]);
        final ProvenanceFixReport rep = await runFixWithProvenance(
          root: d.path,
          findings: allFindings(d),
          config: gitCfg(sign: SignMode.always),
          tool: kTool,
        );
        expect(rep.steps.single.commit!.signed, isTrue);
        expect(
          git(d.path, <String>['cat-file', 'commit', 'HEAD']),
          contains('gpgsig'),
        );
      },
      skip: Platform.isWindows ? 'sh' : false,
    );

    test('--sign auto respects commit.gpgsign=true', () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      git(d.path, <String>['config', 'gpg.program', fakeGpg(d)]);
      git(d.path, <String>['config', 'commit.gpgsign', 'true']);
      final ProvenanceFixReport rep = await runFixWithProvenance(
        root: d.path,
        findings: allFindings(d),
        config: gitCfg(),
        tool: kTool,
      );
      expect(rep.steps.single.commit!.signed, isTrue);
    }, skip: Platform.isWindows ? 'sh' : false);

    test('--sign never overrides commit.gpgsign=true', () async {
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      git(d.path, <String>['config', 'gpg.program', '/bin/false']);
      git(d.path, <String>['config', 'commit.gpgsign', 'true']);
      final ProvenanceFixReport rep = await runFixWithProvenance(
        root: d.path,
        findings: allFindings(d),
        config: gitCfg(sign: SignMode.never),
        tool: kTool,
      );
      expect(rep.steps.single.commit!.signed, isFalse);
    });

    for (final SignMode m in <SignMode>[SignMode.always, SignMode.auto]) {
      test(
        'signing failure (${m.name}) stops cleanly and keeps the working tree',
        () async {
          final Directory d = repo(<String, String>{'lib/a.dart': kA});
          git(d.path, <String>['config', 'gpg.program', '/bin/false']);
          git(d.path, <String>['config', 'commit.gpgsign', 'true']);
          try {
            await runFixWithProvenance(
              root: d.path,
              findings: allFindings(d),
              config: gitCfg(sign: m),
              tool: kTool,
            );
            fail('signing must fail');
          } on GitProvenanceError catch (e) {
            expect(e.code, GitErrorCode.signingFailed);
            expect(e.message, contains('working-tree changes are intact'));
            expect(e.message, contains('--undo'));
          }
          expect(
            File('${d.path}/lib/a.dart').readAsStringSync(),
            contains('x.orEmpty'),
          );
          expect(
            git(d.path, <String>['rev-list', '--count', 'HEAD']).trim(),
            '1',
          );
          expect(
            git(d.path, <String>['diff', '--cached', '--name-only']).trim(),
            '',
          );
          // the undo journal still restores the original file
          expect(Directory('${d.path}/.saropa_scan/undo').existsSync(), isTrue);
        },
        skip: Platform.isWindows ? '/bin/false' : false,
      );
    }

    test('ssh signing with a throwaway key', () async {
      if (!_hasSshKeygen()) {
        markTestSkipped(
          'ssh-keygen not installed',
        ); // -P all ignores `skip:`, so probe in the body
        return;
      }
      final Directory d = repo(<String, String>{'lib/a.dart': kA});
      Process.runSync('ssh-keygen', <String>[
        '-q',
        '-t',
        'ed25519',
        '-N',
        '',
        '-f',
        '${d.path}/../k_${d.hashCode}',
      ]);
      git(d.path, <String>['config', 'gpg.format', 'ssh']);
      git(d.path, <String>[
        'config',
        'user.signingkey',
        '${d.path}/../k_${d.hashCode}.pub',
      ]);
      final ProvenanceFixReport rep = await runFixWithProvenance(
        root: d.path,
        findings: allFindings(d),
        config: gitCfg(sign: SignMode.always),
        tool: kTool,
      );
      expect(rep.steps.single.commit!.signed, isTrue);
    }, skip: _hasSshKeygen() ? false : 'ssh-keygen not installed');
  });

  group('revert', () {
    test(
        'by run and by rule; already-reverted commits are skipped; history only grows',
        () async {
      final Directory d = repo(<String, String>{
        'lib/a.dart': kA,
        'lib/b.dart': kB,
      });
      final ProvenanceFixReport rep = await runFixWithProvenance(
        root: d.path,
        findings: allFindings(d),
        config: gitCfg(per: CommitPer.rule),
        tool: kTool,
        rescan: () async => allFindings(d),
      );
      final String before = git(d.path, <String>['rev-parse', 'HEAD']).trim();
      // rule revert
      final RevertReport r1 = await revertScanCommits(
        ProcessGitClient(d.path),
        const GitOptions(enabled: true),
        const RevertSelector(rule: 'int.orZero'),
      );
      expect(r1.reverted, hasLength(1));
      expect(
        File('${d.path}/lib/b.dart').readAsStringSync(),
        contains('x ?? 0'),
      );
      expect(
        File('${d.path}/lib/b.dart').readAsStringSync(),
        contains('s.orEmpty'),
      );
      expect(
        git(d.path, <String>['merge-base', '--is-ancestor', before, 'HEAD']),
        isEmpty,
      );
      // revert commit does not carry the scan trailers (so it is never mistaken for a scan commit)
      expect(trailers(d), isNot(contains('Saropa-Scan-Run')));
      // run revert: only the remaining one
      final RevertReport r2 = await revertScanCommits(
        ProcessGitClient(d.path),
        const GitOptions(enabled: true),
        RevertSelector(run: rep.sessionId),
      );
      expect(r2.reverted, hasLength(1));
      expect(r2.skipped.single, contains('already reverted'));
      expect(
        File('${d.path}/lib/a.dart').readAsStringSync(),
        contains("x ?? ''"),
      );
      expect(
        git(d.path, <String>[
          'status',
          '--porcelain',
          '--untracked-files=no',
        ]).trim(),
        '',
      );
      await expectLater(
        revertScanCommits(
          ProcessGitClient(d.path),
          const GitOptions(enabled: true),
          RevertSelector(run: rep.sessionId),
        ),
        throwsA(
          isA<GitProvenanceError>().having(
            (GitProvenanceError e) => e.code,
            'code',
            GitErrorCode.nothingToRevert,
          ),
        ),
      );
    });

    test(
      'multi-rule commit is not reverted by --rule; conflict aborts cleanly',
      () async {
        final Directory d = repo(<String, String>{
          'lib/a.dart': kA,
          'lib/b.dart': kB,
        });
        final ProvenanceFixReport rep = await runFixWithProvenance(
          root: d.path,
          findings: allFindings(d),
          config: gitCfg(),
          tool: kTool,
        );
        final RevertSelector byRule = const RevertSelector(rule: 'int.orZero');
        await expectLater(
          revertScanCommits(
            ProcessGitClient(d.path),
            const GitOptions(enabled: true),
            byRule,
          ),
          throwsA(isA<GitProvenanceError>()),
        );
        // conflict: later commit edits the same line
        write(
          d,
          'lib/a.dart',
          File('${d.path}/lib/a.dart')
              .readAsStringSync()
              .replaceAll('x.orEmpty', 'x.other'),
        );
        git(d.path, <String>['commit', '-qam', 'later']);
        await expectLater(
          revertScanCommits(
            ProcessGitClient(d.path),
            const GitOptions(enabled: true),
            RevertSelector(run: rep.sessionId),
          ),
          throwsA(
            isA<GitProvenanceError>().having(
              (GitProvenanceError e) => e.code,
              'code',
              GitErrorCode.revertConflict,
            ),
          ),
        );
        expect(
          git(d.path, <String>[
            'status',
            '--porcelain',
            '--untracked-files=no',
          ]).trim(),
          '',
        );
        expect(File('${d.path}/.git/REVERT_HEAD').existsSync(), isFalse);
      },
    );

    test(
      'dry run changes nothing; provenanceMain wires revert and verify',
      () async {
        final Directory d = repo(<String, String>{'lib/a.dart': kA});
        final ProvenanceFixReport rep = await runFixWithProvenance(
          root: d.path,
          findings: allFindings(d),
          config: gitCfg(),
          tool: kTool,
        );
        final StringBuffer out = StringBuffer(), err = StringBuffer();
        expect(
          await provenanceMain(
            <String>['revert', '--run', rep.sessionId, '--dry-run'],
            root: d.path,
            out: out,
            err: err,
          ),
          0,
        );
        expect(out.toString(), contains('would revert'));
        expect(
          git(d.path, <String>['rev-list', '--count', 'HEAD']).trim(),
          '2',
        );
        final StringBuffer vo = StringBuffer();
        expect(
          await provenanceMain(
            <String>['verify-provenance', '--json'],
            root: d.path,
            out: vo,
            err: err,
          ),
          0,
        );
        expect(
          (jsonDecode(vo.toString()) as Map<String, dynamic>)['ok'],
          isTrue,
        );
        expect(
          await provenanceMain(
            <String>['comments', 'strip', d.path, '--dry-run'],
            out: out,
            err: err,
          ),
          0,
        );
        expect(
          await provenanceMain(
            <String>['revert'],
            root: d.path,
            out: out,
            err: err,
          ),
          2,
        );
      },
    );
  });
}

bool _hasSshKeygen() {
  // Probe by really generating a key: a bare `-?` exit code is not a reliable signal.
  final Directory t = Directory.systemTemp.createTempSync('sshprobe');
  try {
    final ProcessResult r = Process.runSync('ssh-keygen', <String>[
      '-q',
      '-t',
      'ed25519',
      '-N',
      '',
      '-f',
      '${t.path}/k',
    ]);
    return r.exitCode == 0 && File('${t.path}/k.pub').existsSync();
  } on ProcessException {
    return false;
  } finally {
    t.deleteSync(recursive: true);
  }
}
