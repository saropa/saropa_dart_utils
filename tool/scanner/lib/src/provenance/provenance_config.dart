/// Configuration for the provenance layer (comments, manifest, git).
library;

import 'package:args/args.dart';
import '../json_access.dart'; // jsonReq/jsonOpt: lint-clean JSON reads

/// How much a replacement comment says.
enum CommentMode {
  off,
  brief,
  full;

  static CommentMode parse(
    Object? v, {
    CommentMode fallback = CommentMode.brief,
  }) {
    for (final CommentMode m in CommentMode.values) {
      if (m.name == '$v') return m;
    }
    return fallback;
  }
}

/// Where a brief comment goes. `above` (default) is always safe; `eol` is used
/// only when the line end is provably outside strings/comments, else `above`.
enum CommentPlacement {
  above,
  eol;

  static CommentPlacement parse(Object? v) => '$v' == 'eol' ? eol : above;
}

/// How commits are grouped.
enum CommitPer {
  rule,
  cluster,
  run;

  static CommitPer parse(Object? v) {
    for (final CommitPer m in CommitPer.values) {
      if (m.name == '$v') return m;
    }
    return run;
  }
}

/// git commit signing policy.
enum SignMode {
  auto,
  always,
  never;

  static SignMode parse(Object? v) {
    for (final SignMode m in SignMode.values) {
      if (m.name == '$v') return m;
    }
    return auto;
  }
}

/// Git integration options. [enabled] is false unless the user asked for it
/// (`--git`, `--branch`, `--commit-per` or `provenance.git.enabled: true`).
class GitOptions {
  const GitOptions({
    this.enabled = false,
    this.branch = false,
    this.branchName,
    this.commitPer = CommitPer.run,
    this.allowDirty = false,
    this.sign = SignMode.auto,
    this.signKey,
    this.notes = true,
    this.commitManifest = true,
    this.coAuthors = const <String>[],
  });

  final bool enabled;

  /// Create a branch first (`saropa-scan/<ts>` unless [branchName] is set).
  final bool branch;
  final String? branchName;
  final CommitPer commitPer;

  /// Allow unrelated local modifications. Files the fix touches must still be
  /// unmodified.
  final bool allowDirty;
  final SignMode sign;

  /// Optional key id passed as `-S<key>` with `--sign always`.
  final String? signKey;

  /// Write `git notes --ref=saropa_scan` metadata.
  final bool notes;

  /// Force-add the manifest into the commit (it is usually git-ignored).
  final bool commitManifest;
  final List<String> coAuthors;
}

/// All provenance settings.
class ProvenanceConfig {
  const ProvenanceConfig({
    this.comment = CommentMode.brief,
    this.placement = CommentPlacement.above,
    this.manifest = true,
    this.git = const GitOptions(),
  });

  final CommentMode comment;
  final CommentPlacement placement;

  /// Write `.saropa_scan/provenance/<runId>.json` for every applied run.
  final bool manifest;
  final GitOptions git;

  /// Parses the decoded `provenance:` YAML/JSON map (null = defaults).
  factory ProvenanceConfig.fromMap(Map<dynamic, dynamic>? m) {
    if (m == null) return const ProvenanceConfig();
    final Object? g = m['git'];
    return ProvenanceConfig(
      comment: CommentMode.parse(m['comment']),
      placement: CommentPlacement.parse(m['placement']),
      manifest: m['manifest'] != false,
      git: g is Map ? _gitFromMap(g) : const GitOptions(),
    );
  }

  /// Registers the provenance flags on a `fix` parser.
  static void addFlags(ArgParser p) {
    p
      ..addOption(
        'comment',
        allowed: <String>['off', 'brief', 'full'],
        help:
            'Comment left at each fixed site (default brief; config: provenance.comment).',
      )
      ..addOption(
        'provenance-comment',
        allowed: <String>['off', 'brief', 'full'],
        hide: true,
        help: 'Alias of --comment.',
      )
      ..addOption(
        'comment-placement',
        allowed: <String>['above', 'eol'],
        help: 'Where brief comments go.',
      )
      ..addFlag(
        'provenance-manifest',
        defaultsTo: null,
        negatable: true,
        help: 'Write .saropa_scan/provenance/<runId>.json.',
      )
      ..addFlag(
        'git',
        defaultsTo: null,
        negatable: true,
        help:
            'Commit applied fixes with provenance trailers (--no-git: never run git, '
            'even if the config enables it).',
      )
      ..addOption(
        'branch',
        help:
            'Create a branch first (empty value or "auto" = saropa-scan/<timestamp>).',
      )
      ..addOption(
        'commit-per',
        allowed: <String>['rule', 'cluster', 'run'],
        help: 'Commit granularity (default run).',
      )
      ..addFlag(
        'allow-dirty',
        defaultsTo: null,
        negatable: false,
        help: 'Allow unrelated local changes.',
      )
      ..addOption(
        'sign',
        allowed: <String>['auto', 'always', 'never'],
        help: 'Commit signing (default auto = git config).',
      )
      ..addOption('sign-key', help: 'Key id for --sign always.')
      ..addFlag(
        'notes',
        defaultsTo: null,
        negatable: true,
        help: 'Write git notes (refs/notes/saropa_scan).',
      )
      ..addMultiOption(
        'co-author',
        help: 'Co-authored-by trailer, "Name <email>".',
      );
  }

  /// Merges [r] (CLI flags win) over [base] (from saropa_scan.yaml).
  factory ProvenanceConfig.fromArgs(
    ArgResults r, [
    ProvenanceConfig base = const ProvenanceConfig(),
  ]) {
    final GitOptions g = base.git;
    final bool wantsGit = r['git'] == false
        ? false
        : (r['git'] == true ||
            r['branch'] != null ||
            r['commit-per'] != null ||
            g.enabled);
    final Object? b = r['branch'];
    return ProvenanceConfig(
      comment: (r['comment'] ?? r['provenance-comment']) != null
          ? CommentMode.parse(r['comment'] ?? r['provenance-comment'])
          : base.comment,
      placement: r['comment-placement'] != null
          ? CommentPlacement.parse(r['comment-placement'])
          : base.placement,
      manifest: (r['provenance-manifest'] as bool?) ?? base.manifest,
      git: GitOptions(
        enabled: wantsGit,
        branch: b != null || g.branch,
        branchName:
            (b is String && b.isNotEmpty && b != 'auto') ? b : g.branchName,
        commitPer: r['commit-per'] != null
            ? CommitPer.parse(r['commit-per'])
            : g.commitPer,
        allowDirty: (r['allow-dirty'] as bool?) ?? g.allowDirty,
        sign: r['sign'] != null ? SignMode.parse(r['sign']) : g.sign,
        signKey: (r['sign-key'] as String?) ?? g.signKey,
        notes: (r['notes'] as bool?) ?? g.notes,
        commitManifest: g.commitManifest,
        coAuthors: <String>[
          ...g.coAuthors,
          // WHY: ArgResults typed accessor instead of a raw `args['k'] as T` cast (require_null_safe_json_access).
          ...(r.multiOption('co-author')),
        ],
      ),
    );
  }
}

GitOptions _gitFromMap(Map<dynamic, dynamic> m) => GitOptions(
      enabled: m['enabled'] == true,
      branch: m['branch'] == true || m['branch'] is String,
      branchName: m['branch'] is String ? jsonReq<String>(m, 'branch') : null,
      commitPer: CommitPer.parse(m['commitPer']),
      allowDirty: m['allowDirty'] == true,
      sign: SignMode.parse(m['sign']),
      signKey: jsonOpt<String>(m, 'signKey'),
      notes: m['notes'] != false,
      commitManifest: m['commitManifest'] != false,
      coAuthors: (m['coAuthors'] is List)
          ? (jsonReq<List<dynamic>>(m, 'coAuthors'))
              .map((Object? e) => '$e')
              .toList()
          : const <String>[],
    );
