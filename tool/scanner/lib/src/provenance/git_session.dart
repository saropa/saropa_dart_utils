/// Git preconditions, branch creation, pathspec-limited commits with trailers,
/// notes and signing. Never pushes, amends, rewrites history or uses
/// `--no-verify`; user hooks always run.
library;

import 'dart:convert';
import 'dart:io';

import 'git_client.dart';
import 'provenance_config.dart';

/// Why a git operation was refused or failed.
enum GitErrorCode {
  gitMissing,
  notARepo,
  detachedHead,
  mergeInProgress,
  rebaseInProgress,
  cherryPickInProgress,
  revertInProgress,
  dirtyTree,
  dirtyTargets,
  branchExists,
  badBranchName,
  signingFailed,
  hookRejected,
  commitFailed,
  tooManyPaths,
  nothingToRevert,
  revertConflict,
}

class GitProvenanceError implements Exception {
  GitProvenanceError(this.code, this.message, {this.hint});
  final GitErrorCode code;
  final String message;
  final String? hint;
  @override
  String toString() =>
      'saropa_scan git: $message${hint == null ? '' : '\n  $hint'}';
}

/// Facts about the repository, from [GitSession.preflight].
class GitContext {
  GitContext({
    required this.topLevel,
    required this.prefix,
    required this.unborn,
    required this.branchName,
    required this.gitVersion,
    required this.tracked,
    required this.submodules,
    required this.gitDir,
  });
  final String topLevel;

  /// Scan root relative to the work tree top, posix, `''` or `dir/sub/`.
  final String prefix;
  final bool unborn;
  final String branchName;
  final (int, int, int) gitVersion;
  final Set<String> tracked;
  final List<String> submodules;
  final String gitDir;

  bool get supportsPathspecFromFile =>
      gitVersion.$1 > 2 || (gitVersion.$1 == 2 && gitVersion.$2 >= 25);
}

/// One commit's worth of applied work.
class StepSpec {
  StepSpec({
    required this.stepId,
    required this.sessionId,
    required this.kind,
    required this.label,
    required this.rules,
    required this.assurances,
    required this.files,
    required this.manifest,
    this.manifestRelPath,
    this.editCount = 0,
  });

  final String stepId;
  final String sessionId;

  /// `rule`, `cluster` or `run`.
  final String kind;

  /// Rule id / cluster id / `run`.
  final String label;
  final List<String> rules;
  final List<String> assurances;

  /// Root-relative posix paths changed by this step.
  final List<String> files;

  /// Sealed manifest (has `digest`).
  final Map<String, dynamic> manifest;

  /// Root-relative manifest path when it should be part of the commit.
  final String? manifestRelPath;
  final int editCount;
}

/// Result of [GitSession.commitStep].
class CommitOutcome {
  CommitOutcome({
    required this.sha,
    required this.message,
    required this.committedFiles,
    required this.excluded,
    required this.warnings,
    required this.signed,
    required this.noteWritten,
    required this.hookLeftovers,
    required this.hookModifiedCommitted,
  });

  /// Null when there was nothing to commit.
  final String? sha;
  final String message;
  final List<String> committedFiles;

  /// Files that were changed on disk but cannot be committed (outside repo,
  /// in a submodule, untracked/ignored), with the reason.
  final Map<String, String> excluded;
  final List<String> warnings;
  final bool signed;
  final bool noteWritten;

  /// Files a hook changed but did not add to the commit (left dirty).
  final List<String> hookLeftovers;

  /// Files whose committed blob differs from what the tool wrote (a hook
  /// reformatted and re-added them).
  final List<String> hookModifiedCommitted;
}

/// Characters that must not reach commit trailers/subjects.
String oneLine(String s) => s.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();

final RegExp _coAuthorRe = RegExp(r'^[^<>\r\n]+ <[^<>\s]+@[^<>\s]+>$');

/// Subject + body + trailers. Pure.
String buildCommitMessage(
  StepSpec s, {
  required String catalogHash,
  List<String> coAuthors = const <String>[],
  int maxFileLines = 30,
}) {
  final String edits = s.editCount == 1 ? '1 edit' : '${s.editCount} edits';
  String subject;
  switch (s.kind) {
    case 'rule':
      subject =
          'saropa_scan: apply ${s.label} ($edits, ${s.files.length} ${s.files.length == 1 ? 'file' : 'files'})';
    case 'cluster':
      subject = 'saropa_scan: dedupe cluster ${s.label} ($edits)';
    default:
      subject =
          'saropa_scan: apply ${s.rules.length} ${s.rules.length == 1 ? 'rule' : 'rules'} '
          '($edits, ${s.files.length} ${s.files.length == 1 ? 'file' : 'files'})';
  }
  subject = oneLine(subject);
  if (subject.length > 72) subject = '${subject.substring(0, 71)}…';
  final StringBuffer b = StringBuffer()
    ..writeln(subject)
    ..writeln()
    ..writeln('Automated replacement by saropa_scan; review before merging.')
    ..writeln()
    ..writeln('Rules: ${s.rules.map(oneLine).join(', ')}')
    ..writeln('Assurance: ${s.assurances.map(oneLine).join(', ')}')
    ..writeln('Files:');
  final int shown =
      s.files.length > maxFileLines ? maxFileLines : s.files.length;
  for (int i = 0; i < shown; i++) {
    b.writeln('  - ${oneLine(s.files[i])}');
  }
  if (s.files.length > shown)
    b.writeln('  ... and ${s.files.length - shown} more (see the manifest)');
  b.writeln();
  for (final String r in s.rules) {
    b.writeln('Saropa-Scan-Rule: ${oneLine(r)}');
  }
  b
    ..writeln('Saropa-Scan-Run: ${oneLine(s.sessionId)}')
    ..writeln('Saropa-Scan-Step: ${oneLine(s.stepId)}');
  for (final String a in s.assurances) {
    b.writeln('Saropa-Scan-Assurance: ${oneLine(a)}');
  }
  b
    ..writeln('Saropa-Scan-Catalog: ${oneLine(catalogHash)}')
    ..writeln('Saropa-Scan-Manifest: ${s.manifest['digest']}');
  for (final String c in coAuthors) {
    if (_coAuthorRe.hasMatch(c)) b.writeln('Co-authored-by: $c');
  }
  return b.toString();
}

/// Parses `Key: value` trailers from the last paragraph of [message].
Map<String, List<String>> parseTrailers(String message) {
  final List<String> paras = message.trimRight().split(RegExp(r'\n\s*\n'));
  final Map<String, List<String>> out = <String, List<String>>{};
  if (paras.length < 2) return out;
  for (final String line in paras.last.split('\n')) {
    final Match? m =
        RegExp(r'^([A-Za-z][A-Za-z0-9-]*):[ \t]+(.*?)\s*$').firstMatch(line);
    if (m == null) return <String, List<String>>{}; // not a pure trailer block
    (out[m.group(1)!] ??= <String>[]).add(m.group(2)!);
  }
  return out;
}

(int, int, int) _parseVersion(String s) {
  final Match? m = RegExp(r'(\d+)\.(\d+)(?:\.(\d+))?').firstMatch(s);
  if (m == null) return (0, 0, 0);
  // tryParse: overflowing digit groups are treated like "no version found"
  // (the same (0,0,0) sentinel as the no-match case above).
  final int? major = int.tryParse(m.group(1) ?? '');
  final int? minor = int.tryParse(m.group(2) ?? '');
  final int? patch = int.tryParse(m.group(3) ?? '0');
  if (major == null || minor == null || patch == null) return (0, 0, 0);
  return (major, minor, patch);
}

/// Git workflow for one fix session.
class GitSession {
  GitSession(this.git, this.options, {bool Function(String path)? pathExists})
      : _exists = pathExists ??
            ((String p) =>
                FileSystemEntity.typeSync(p) != FileSystemEntityType.notFound);

  final GitClient git;
  final GitOptions options;
  final bool Function(String) _exists;
  GitContext? _ctx;

  GitContext get context =>
      _ctx ?? (throw StateError('call preflight() first'));

  Future<GitResult> _git(
    List<String> args, {
    String? stdin,
    Map<String, String>? env,
  }) async {
    try {
      return await git.run(args, stdin: stdin, env: env);
    } on ProcessException catch (e) {
      throw GitProvenanceError(
        GitErrorCode.gitMissing,
        'cannot run git: ${e.message}',
        hint: 'Install git and make sure it is on PATH.',
      );
    }
  }

  /// Verifies the repository state and returns the facts. [targetFiles] are
  /// root-relative paths the run intends to modify.
  Future<GitContext> preflight({
    List<String> targetFiles = const <String>[],
  }) async {
    final GitResult ver = await _git(<String>['--version']);
    final GitResult inside = await _git(<String>[
      'rev-parse',
      '--is-inside-work-tree',
    ]);
    if (!inside.ok || inside.stdout.trim() != 'true') {
      throw GitProvenanceError(
        GitErrorCode.notARepo,
        'not inside a git work tree (${git.workDir})',
        hint: 'Run inside a repository, or drop --git/--branch/--commit-per.',
      );
    }
    final String top =
        (await _git(<String>['rev-parse', '--show-toplevel'])).stdout.trim();
    final String prefix =
        (await _git(<String>['rev-parse', '--show-prefix'])).stdout.trim();
    final GitResult gd = await _git(<String>[
      'rev-parse',
      '--absolute-git-dir',
    ]);
    final String gitDir = gd.ok ? gd.stdout.trim() : '';

    final GitResult sym = await _git(<String>['symbolic-ref', '-q', 'HEAD']);
    if (!sym.ok) {
      throw GitProvenanceError(
        GitErrorCode.detachedHead,
        'HEAD is detached',
        hint:
            'Check out a branch first (git switch <branch>), or use --branch on a branch tip.',
      );
    }
    final String branch = sym.stdout.trim().replaceFirst('refs/heads/', '');

    Future<bool> inProgress(String name) async {
      final GitResult r = await _git(<String>['rev-parse', '--git-path', name]);
      if (!r.ok) return false;
      final String path = r.stdout.trim();
      final String abs =
          (path.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path))
              ? path
              : '${git.workDir}/$path';
      return _exists(abs);
    }

    if (await inProgress('MERGE_HEAD')) {
      throw GitProvenanceError(
        GitErrorCode.mergeInProgress,
        'a merge is in progress',
        hint:
            'Finish it (git merge --continue) or abort it (git merge --abort).',
      );
    }
    if (await inProgress('rebase-merge') || await inProgress('rebase-apply')) {
      throw GitProvenanceError(
        GitErrorCode.rebaseInProgress,
        'a rebase (or am) is in progress',
        hint:
            'Finish it (git rebase --continue) or abort it (git rebase --abort).',
      );
    }
    if (await inProgress('CHERRY_PICK_HEAD')) {
      throw GitProvenanceError(
        GitErrorCode.cherryPickInProgress,
        'a cherry-pick is in progress',
        hint: 'git cherry-pick --continue or --abort.',
      );
    }
    if (await inProgress('REVERT_HEAD')) {
      throw GitProvenanceError(
        GitErrorCode.revertInProgress,
        'a revert is in progress',
        hint: 'git revert --continue or --abort.',
      );
    }

    final bool unborn = !(await _git(<String>[
      'rev-parse',
      '--verify',
      '-q',
      'HEAD',
    ]))
        .ok;

    final GitResult ls = await _git(<String>[
      'ls-files',
      '-z',
      '--stage',
      '--full-name',
    ]);
    final Set<String> tracked = <String>{};
    final List<String> subs = <String>[];
    for (final String rec in ls.stdout.split('\u0000')) {
      if (rec.isEmpty) continue;
      final int tab = rec.indexOf('\t');
      if (tab < 0) continue;
      final String path = rec.substring(tab + 1);
      if (rec.startsWith('160000')) {
        subs.add(path);
      } else {
        tracked.add(path);
      }
    }

    final GitContext ctx = GitContext(
      topLevel: top,
      prefix: prefix,
      unborn: unborn,
      branchName: branch,
      gitVersion: _parseVersion(ver.stdout),
      tracked: tracked,
      submodules: subs,
      gitDir: gitDir,
    );
    _ctx = ctx;

    final Set<String> dirty = await _dirtyPaths(ignoreStagedNew: unborn);
    if (!options.allowDirty && dirty.isNotEmpty) {
      final List<String> l = dirty.toList()..sort();
      throw GitProvenanceError(
        GitErrorCode.dirtyTree,
        'working tree has uncommitted changes to tracked files: '
        '${l.take(8).join(', ')}${l.length > 8 ? ', ... (${l.length} total)' : ''}',
        hint:
            'Commit or stash them, or pass --allow-dirty (the fix then still refuses files you modified).',
      );
    }
    final Set<String> targets = <String>{
      for (final String t in targetFiles)
        if (repoPath(t) != null) repoPath(t)!,
    };
    final List<String> clash = dirty.where(targets.contains).toList()..sort();
    if (clash.isNotEmpty) {
      throw GitProvenanceError(
        GitErrorCode.dirtyTargets,
        'files the fix would modify have local changes: ${clash.take(8).join(', ')}',
        hint:
            'Commit/stash those files first; a commit must contain only the tool\'s edits.',
      );
    }
    return ctx;
  }

  /// Dirty tracked paths (staged or not), repo-relative.
  Future<Set<String>> _dirtyPaths({bool ignoreStagedNew = false}) async {
    final GitResult st = await _git(<String>[
      'status',
      '--porcelain=v1',
      '-z',
      '--untracked-files=no',
    ]);
    final Set<String> out = <String>{};
    final List<String> parts = st.stdout.split('\u0000');
    for (int i = 0; i < parts.length; i++) {
      final String r = parts[i];
      if (r.length < 4) continue;
      final String x = r[0], y = r[1];
      // Before the first commit every staged file is "new"; that alone is not
      // a local modification of the file.
      if (!(ignoreStagedNew && x == 'A' && y == ' ')) out.add(r.substring(3));
      if (x == 'R' || x == 'C' || y == 'R' || y == 'C') {
        i++; // next record is the origin path
        if (i < parts.length && parts[i].isNotEmpty) out.add(parts[i]);
      }
    }
    return out;
  }

  /// Root-relative path -> repo-relative path, or null when outside the repo.
  String? repoPath(String rootRel) {
    final String n = _normalize(rootRel);
    if (n.isEmpty ||
        n.startsWith('../') ||
        n == '..' ||
        n.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(n)) {
      return null;
    }
    return '${context.prefix}$n';
  }

  static String _normalize(String s) {
    final List<String> out = <String>[];
    for (final String seg in s.replaceAll(r'\', '/').split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (out.isNotEmpty && out.last != '..') {
          out.removeLast();
        } else {
          out.add('..');
        }
      } else {
        out.add(seg);
      }
    }
    return out.join('/');
  }

  /// Creates and switches to `saropa-scan/<sessionId>` (or the configured name).
  Future<String> createBranch(String sessionId) async {
    final String name = options.branchName ?? 'saropa-scan/$sessionId';
    final GitResult ok = await _git(<String>[
      'check-ref-format',
      '--branch',
      name,
    ]);
    if (!ok.ok) {
      throw GitProvenanceError(
        GitErrorCode.badBranchName,
        'invalid branch name "$name"',
      );
    }
    final GitResult exists = await _git(<String>[
      'rev-parse',
      '--verify',
      '-q',
      'refs/heads/$name',
    ]);
    if (exists.ok) {
      throw GitProvenanceError(
        GitErrorCode.branchExists,
        'branch "$name" already exists',
      );
    }
    final GitResult r = await _git(<String>['checkout', '-b', name]);
    if (!r.ok) {
      throw GitProvenanceError(
        GitErrorCode.commitFailed,
        'cannot create branch "$name": ${r.stderr.trim()}',
      );
    }
    return name;
  }

  /// Git blob ids (after clean filters such as autocrlf) of root-relative
  /// [files]; entries that cannot be hashed are omitted.
  Future<Map<String, String>> blobIds(List<String> files) async {
    final Map<String, String> out = <String, String>{};
    for (final List<String> chunk in _chunks(files)) {
      final GitResult r = await _git(<String>['hash-object', '--', ...chunk]);
      if (!r.ok) continue;
      final List<String> ids =
          r.stdout.split('\n').where((String s) => s.isNotEmpty).toList();
      if (ids.length != chunk.length) continue;
      for (int i = 0; i < chunk.length; i++) {
        out[chunk[i]] = ids[i];
      }
    }
    return out;
  }

  /// Splits paths into batches that stay far below OS argument limits.
  static Iterable<List<String>> _chunks(
    List<String> paths, {
    int maxChars = 16000,
    int maxCount = 400,
  }) sync* {
    List<String> cur = <String>[];
    int chars = 0;
    for (final String p in paths) {
      if (cur.isNotEmpty &&
          (chars + p.length + 1 > maxChars || cur.length >= maxCount)) {
        yield cur;
        cur = <String>[];
        chars = 0;
      }
      cur.add(p);
      chars += p.length + 1;
    }
    if (cur.isNotEmpty) yield cur;
  }

  bool _signingExpected(bool configGpgSign) =>
      options.sign == SignMode.always ||
      (options.sign == SignMode.auto && configGpgSign);

  List<String> get _signArgs {
    switch (options.sign) {
      case SignMode.always:
        return <String>[
          options.signKey == null ? '-S' : '--gpg-sign=${options.signKey}',
        ];
      case SignMode.never:
        return <String>['--no-gpg-sign'];
      case SignMode.auto:
        return const <String>[];
    }
  }

  /// Commits exactly [step.files] (+ manifest) with `git commit --only`, so
  /// unrelated staged changes are never included. Throws [GitProvenanceError]
  /// (working tree untouched, index restored) when signing or a hook fails.
  Future<CommitOutcome> commitStep(
    StepSpec step, {
    required String catalogHash,
  }) async {
    final GitContext ctx = context;
    final List<String> warnings = <String>[];
    final Map<String, String> excluded = <String, String>{};
    final Map<String, String> repoToRoot = <String, String>{};
    for (final String f in step.files) {
      final String? rp = repoPath(f);
      if (rp == null) {
        excluded[f] = 'outside the repository';
      } else if (ctx.submodules.any(
        (String s) => rp == s || rp.startsWith('$s/'),
      )) {
        excluded[f] = 'inside a submodule (commit it in that repository)';
      } else if (!ctx.tracked.contains(rp)) {
        excluded[f] = 'not tracked by git (untracked or ignored)';
      } else {
        repoToRoot[rp] = _normalize(f);
      }
    }
    excluded.forEach(
      (String f, String why) => warnings.add('not committed: $f ($why)'),
    );

    // Pathspecs are interpreted relative to the working directory (the scan
    // root), so commands use root-relative paths; repo-relative ones are only
    // for blob lookups and comparisons with git's own (top-relative) output.
    String? manifestRepo;
    if (step.manifestRelPath != null &&
        options.commitManifest &&
        repoPath(step.manifestRelPath!) != null) {
      manifestRepo = _normalize(step.manifestRelPath!);
    }
    final List<String> paths = <String>[
      ...repoToRoot.values.toList()..sort(),
      if (manifestRepo != null) manifestRepo,
    ];
    if (repoToRoot.isEmpty) {
      warnings.add('nothing committable in step ${step.stepId}');
      return CommitOutcome(
        sha: null,
        message: '',
        committedFiles: const <String>[],
        excluded: excluded,
        warnings: warnings,
        signed: false,
        noteWritten: false,
        hookLeftovers: const <String>[],
        hookModifiedCommitted: const <String>[],
      );
    }

    final String message = buildCommitMessage(
      step,
      catalogHash: catalogHash,
      coAuthors: options.coAuthors,
    );
    final bool cfgSign =
        (await _git(<String>['config', '--bool', '--get', 'commit.gpgsign']))
                .stdout
                .trim() ==
            'true';

    // Expected blobs (what git should store) for hook-modification detection.
    final Map<String, String> expectedBlob = await blobIds(
      repoToRoot.values.toList(),
    );

    // Stage the (usually ignored) manifest so --only can include it.
    if (manifestRepo != null) {
      final GitResult a = await _git(<String>['add', '-f', '--', manifestRepo]);
      if (!a.ok) {
        manifestRepo = null;
        paths.removeLast();
        warnings.add('manifest not committed: ${a.stderr.trim()}');
      }
    }

    final List<String> args = <String>[
      'commit',
      '--only',
      '--cleanup=whitespace',
      '-F',
      '-',
      ..._signArgs,
    ];
    File? specFile;
    if (ctx.supportsPathspecFromFile) {
      specFile = File(
        '${Directory.systemTemp.createTempSync('saropa_pathspec').path}/paths',
      )..writeAsBytesSync(utf8.encode('${paths.join('\u0000')}\u0000'));
      args.addAll(<String>[
        '--pathspec-from-file=${specFile.path}',
        '--pathspec-file-nul',
      ]);
    } else {
      final int total = paths.fold(0, (int a, String s) => a + s.length + 1);
      if (total > 20000) {
        throw GitProvenanceError(
          GitErrorCode.tooManyPaths,
          'change set too large for this git (${ctx.gitVersion.$1}.${ctx.gitVersion.$2}); git >= 2.25 is required',
          hint: 'Upgrade git or use --commit-per rule to split the run.',
        );
      }
      args
        ..add('--')
        ..addAll(paths);
    }
    GitResult c;
    try {
      c = await _git(args, stdin: message);
    } finally {
      try {
        specFile?.parent.deleteSync(recursive: true);
      } on Object {
        // temp cleanup is best effort
      }
    }

    if (!c.ok) {
      await _unstage(manifestRepo, ctx.unborn);
      final String err = '${c.stderr}\n${c.stdout}';
      final bool nothing = RegExp(
        r'nothing (added )?to commit|no changes added',
      ).hasMatch(err);
      if (nothing) {
        warnings.add(
          'nothing to commit for step ${step.stepId} (files already match HEAD)',
        );
        return CommitOutcome(
          sha: null,
          message: message,
          committedFiles: const <String>[],
          excluded: excluded,
          warnings: warnings,
          signed: false,
          noteWritten: false,
          hookLeftovers: const <String>[],
          hookModifiedCommitted: const <String>[],
        );
      }
      final bool signHint = RegExp(
        r'gpg failed to sign|failed to write commit object|error: gpg|ssh-keygen|Load key|Couldn.t load public key|no secret key|signing failed|cannot run gpg|unable to sign|No such file or directory.*(gpg|ssh)',
        caseSensitive: false,
      ).hasMatch(err);
      if (_signingExpected(cfgSign) && signHint) {
        throw GitProvenanceError(
          GitErrorCode.signingFailed,
          'commit signing failed; nothing was committed and your working-tree changes are intact.\n${c.stderr.trim()}',
          hint:
              'Fix your signing setup (gpg agent / ssh key), or re-run with --sign never. '
              'Undo the unsigned edits with: saropa_scan fix --undo',
        );
      }
      if (RegExp(r'hook', caseSensitive: false).hasMatch(err) ||
          await _hasCommitHooks()) {
        throw GitProvenanceError(
          GitErrorCode.hookRejected,
          'a git hook rejected the commit; working-tree changes are intact.\n${c.stderr.trim()}${c.stdout.trim().isEmpty ? '' : '\n${c.stdout.trim()}'}',
          hint:
              'Fix what the hook reports and commit the files yourself, or undo with: saropa_scan fix --undo',
        );
      }
      throw GitProvenanceError(
        GitErrorCode.commitFailed,
        'git commit failed: ${c.stderr.trim()}${c.stdout.trim()}',
      );
    }

    final String sha =
        (await _git(<String>['rev-parse', 'HEAD'])).stdout.trim();

    bool signed = false;
    final GitResult raw = await _git(<String>['cat-file', 'commit', 'HEAD']);
    signed = RegExp(
      r'^gpgsig(-sha256)?[ ]',
      multiLine: true,
    ).hasMatch(raw.stdout);
    if (options.sign == SignMode.always && !signed) {
      warnings.add(
        '--sign always was requested but the commit carries no signature',
      );
    }

    // Hook interference: committed blob != expected, or leftover edits.
    final List<String> hookModified = <String>[];
    final GitResult tree = await _git(<String>[
      'cat-file',
      '--batch-check',
    ], stdin: '${repoToRoot.keys.map((String k) => 'HEAD:$k').join('\n')}\n');
    if (tree.ok) {
      final List<String> lines =
          tree.stdout.split('\n').where((String s) => s.isNotEmpty).toList();
      final List<String> keys = repoToRoot.keys.toList();
      for (int i = 0; i < lines.length && i < keys.length; i++) {
        final String committed = lines[i].split(' ').first;
        final String? want = expectedBlob[repoToRoot[keys[i]]!];
        if (want != null && committed != want)
          hookModified.add(repoToRoot[keys[i]]!);
      }
    }
    final GitResult left = await _git(<String>[
      'diff-index',
      '--name-only',
      '-z',
      'HEAD',
    ]);
    final Set<String> leftSet =
        left.stdout.split('\u0000').where((String s) => s.isNotEmpty).toSet();
    final List<String> leftovers = <String>[
      for (final MapEntry<String, String> e in repoToRoot.entries)
        if (leftSet.contains(e.key)) e.value,
    ]..sort();
    if (hookModified.isNotEmpty) {
      warnings.add(
        'a hook modified committed files (manifest hashes differ): ${hookModified.join(', ')}',
      );
    }
    if (leftovers.isNotEmpty) {
      warnings.add(
        'a hook left uncommitted changes in: ${leftovers.join(', ')}',
      );
    }

    bool noted = false;
    if (options.notes) {
      noted = await _writeNote(
        sha,
        step,
        ctx,
        hookModified,
        leftovers,
        repoToRoot.values.toList(),
        signed,
      );
      if (!noted) warnings.add('git note not written (refs/notes/saropa_scan)');
    }
    return CommitOutcome(
      sha: sha,
      message: message,
      committedFiles: repoToRoot.values.toList()..sort(),
      excluded: excluded,
      warnings: warnings,
      signed: signed,
      noteWritten: noted,
      hookLeftovers: leftovers,
      hookModifiedCommitted: hookModified..sort(),
    );
  }

  /// True when a pre-commit / commit-msg / prepare-commit-msg hook exists
  /// (honours core.hooksPath), so a failed commit is most likely a hook veto.
  Future<bool> _hasCommitHooks() async {
    final GitResult r = await _git(<String>[
      'rev-parse',
      '--git-path',
      'hooks',
    ]);
    if (!r.ok) return false;
    final String h = r.stdout.trim();
    final String dir =
        (h.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]').hasMatch(h))
            ? h
            : '${git.workDir}/$h';
    for (final String n in <String>[
      'pre-commit',
      'commit-msg',
      'prepare-commit-msg',
    ]) {
      if (_exists('$dir/$n')) return true;
    }
    return false;
  }

  Future<void> _unstage(String? manifestRepo, bool unborn) async {
    if (manifestRepo == null) return;
    if (unborn) {
      await _git(<String>[
        'rm',
        '--cached',
        '-q',
        '-f',
        '--ignore-unmatch',
        '--',
        manifestRepo,
      ]);
    } else {
      await _git(<String>['reset', '-q', '--', manifestRepo]);
    }
  }

  Future<bool> _writeNote(
    String sha,
    StepSpec step,
    GitContext ctx,
    List<String> hookModified,
    List<String> leftovers,
    List<String> files,
    bool signed,
  ) async {
    final Map<String, dynamic> m = step.manifest;
    final Map<String, dynamic> note = <String, dynamic>{
      'schema': 1,
      'tool': m['tool'],
      'catalog': m['catalog'],
      'run': step.sessionId,
      'step': step.stepId,
      'kind': step.kind,
      'rules': step.rules,
      'assurance': step.assurances,
      'manifestDigest': m['digest'],
      'manifestPath': step.manifestRelPath,
      'files': m['files'],
      'edits': m['edits'],
      'hookModified': hookModified,
      'hookLeftovers': leftovers,
      'signed': signed,
    };
    final GitResult r = await _git(<String>[
      'notes',
      '--ref=saropa_scan',
      'add',
      '-f',
      '-F',
      '-',
      sha,
    ], stdin: jsonEncode(note));
    return r.ok;
  }
}
