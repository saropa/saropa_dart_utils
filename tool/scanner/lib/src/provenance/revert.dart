/// Undo via git: finds saropa_scan commits by trailer and `git revert`s them.
library;

import 'git_client.dart';
import 'git_session.dart';
import 'provenance_config.dart';

/// Which commits to revert. At least one field is required.
class RevertSelector {
  const RevertSelector({this.run, this.rule, this.step});
  final String? run;
  final String? rule;
  final String? step;
  bool get isEmpty => run == null && rule == null && step == null;
}

class ScanCommit {
  ScanCommit(this.sha, this.subject, this.trailers);
  final String sha;
  final String subject;
  final Map<String, List<String>> trailers;
  List<String> get rules => trailers['Saropa-Scan-Rule'] ?? const <String>[];
}

class RevertReport {
  RevertReport(this.selected, this.reverted, this.skipped, this.dryRun);
  final List<ScanCommit> selected;

  /// `<original sha> -> <revert sha>`.
  final Map<String, String> reverted;
  final List<String> skipped;
  final bool dryRun;
}

/// Lists scan commits reachable from HEAD (newest first), newest first,
/// excluding those already reverted.
Future<(List<ScanCommit>, List<String>)> findScanCommits(
  GitClient git,
  RevertSelector sel,
) async {
  final GitResult log = await git.run(<String>[
    'log',
    '--format=%H%x1f%s%x1f%B%x1e',
    '--grep=^Saropa-Scan-Run: ',
    'HEAD',
  ]);
  final GitResult rv = await git.run(<String>[
    'log',
    '--format=%B%x1e',
    '--grep=^This reverts commit ',
    'HEAD',
  ]);
  final Set<String> already = RegExp(r'This reverts commit ([0-9a-f]{7,64})')
      .allMatches(rv.stdout)
      .map((Match m) => m.group(1)!)
      .toSet();
  final List<ScanCommit> out = <ScanCommit>[];
  final List<String> skipped = <String>[];
  for (final String rec in log.stdout.split('\u001e')) {
    final List<String> parts = rec.trim().split('\u001f');
    if (parts.length < 3) continue;
    final String sha = parts[0].trim();
    final Map<String, List<String>> tr = parseTrailers(
      parts.sublist(2).join('\u001f'),
    );
    if (!tr.containsKey('Saropa-Scan-Run')) continue;
    if (already.any((String a) => sha.startsWith(a))) {
      skipped.add('${sha.substring(0, 10)}: already reverted');
      continue;
    }
    if (sel.run != null && !(tr['Saropa-Scan-Run']?.contains(sel.run) ?? false))
      continue;
    if (sel.step != null &&
        !(tr['Saropa-Scan-Step']?.contains(sel.step) ?? false))
      continue;
    final ScanCommit c = ScanCommit(sha, parts[1], tr);
    if (sel.rule != null) {
      if (!c.rules.contains(sel.rule)) continue;
      if (c.rules.length > 1) {
        skipped.add(
          '${sha.substring(0, 10)}: contains several rules ${c.rules.join(', ')}; '
          'revert the whole run (--run) instead',
        );
        continue;
      }
    }
    out.add(c);
  }
  return (out, skipped);
}

/// Reverts the selected commits newest-first with `git revert --no-edit`
/// (history is never rewritten; hooks and signing config apply). A conflict
/// aborts the in-flight revert and stops, leaving earlier reverts in place.
Future<RevertReport> revertScanCommits(
  GitClient git,
  GitOptions options,
  RevertSelector sel, {
  bool dryRun = false,
}) async {
  if (sel.isEmpty) {
    throw ArgumentError('revert needs --run, --rule or --step');
  }
  final GitSession session = GitSession(git, options);
  await session.preflight();
  final (List<ScanCommit> commits, List<String> skipped) =
      await findScanCommits(git, sel);
  if (commits.isEmpty) {
    throw GitProvenanceError(
      GitErrorCode.nothingToRevert,
      'no matching saropa_scan commits to revert',
    );
  }
  final Map<String, String> done = <String, String>{};
  if (dryRun) return RevertReport(commits, done, skipped, true);
  final List<String> sign = switch (options.sign) {
    SignMode.always => <String>[
      options.signKey == null ? '-S' : '--gpg-sign=${options.signKey}',
    ],
    SignMode.never => <String>['--no-gpg-sign'],
    SignMode.auto => <String>[],
  };
  for (final ScanCommit c in commits) {
    final GitResult r = await git.run(<String>[
      'revert',
      '--no-edit',
      ...sign,
      c.sha,
    ]);
    if (!r.ok) {
      await git.run(<String>['revert', '--abort']);
      final String err = '${r.stderr}${r.stdout}';
      throw GitProvenanceError(
        GitErrorCode.revertConflict,
        'reverting ${c.sha.substring(0, 10)} failed (${err.contains('conflict') ? 'conflict with later changes' : err.trim()}); '
        'the revert was aborted. Already reverted: ${done.keys.map((String s) => s.substring(0, 10)).join(', ')}',
        hint: 'Revert that commit manually: git revert ${c.sha}',
      );
    }
    done[c.sha] = (await git.run(<String>['rev-parse', 'HEAD'])).stdout.trim();
  }
  return RevertReport(commits, done, skipped, false);
}
