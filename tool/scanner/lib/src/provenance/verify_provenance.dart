/// `saropa_scan verify-provenance [--rev <ref>]`: recomputes what the tool
/// recorded and compares it with git at a revision.
///
/// Proves: the manifest in a scan commit still matches the digest in that
/// commit's `Saropa-Scan-Manifest:` trailer, and the file contents in the
/// commit / at [rev] still match the hashes the tool wrote. Does NOT prove who
/// ran the tool or that the manifest was not forged together with the commit:
/// for authorship use git commit signing.
library;

import 'dart:convert';

import 'git_client.dart';
import 'git_session.dart' show parseTrailers;
import 'manifest.dart';
import '../json_access.dart'; // jsonReq/jsonOpt: lint-clean JSON reads

enum VerifyStatus {
  /// Matches the manifest at the revision.
  ok,

  /// Differs at the revision but matched in the scan commit: edited later.
  drifted,

  /// The scan commit does not contain what the manifest says, or the manifest
  /// does not match its trailer digest.
  tampered,

  /// File absent (at the commit: tampered; at the revision: drifted by delete).
  missing,

  /// Committed content differs because a hook rewrote it (recorded in the note).
  hookModified,

  /// Manifest could not be found (not committed / not in the working tree).
  manifestMissing,

  /// Manifest has no blob id for the file; cannot be checked.
  unverifiable,
}

class VerifyIssue {
  VerifyIssue(this.commit, this.step, this.status, this.detail, {this.file});
  final String commit;
  final String step;
  final VerifyStatus status;
  final String detail;
  final String? file;

  bool get isError =>
      status == VerifyStatus.tampered ||
      status == VerifyStatus.manifestMissing ||
      (status == VerifyStatus.missing);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'commit': commit,
        'step': step,
        'status': status.name,
        if (file != null) 'file': file,
        'detail': detail,
      };
}

class VerifyReport {
  VerifyReport(this.rev, this.commitsChecked, this.filesChecked, this.issues);
  final String rev;
  final int commitsChecked;
  final int filesChecked;
  final List<VerifyIssue> issues;

  bool get hasErrors => issues.any((VerifyIssue i) => i.isError);
  bool get hasDrift =>
      issues.any((VerifyIssue i) => i.status == VerifyStatus.drifted);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'rev': rev,
        'commitsChecked': commitsChecked,
        'filesChecked': filesChecked,
        'ok': !hasErrors,
        'issues': issues.map((VerifyIssue i) => i.toJson()).toList(),
      };

  String toText() {
    final StringBuffer b = StringBuffer()
      ..writeln(
        'verify-provenance @ $rev: $commitsChecked scan commit(s), $filesChecked file(s) checked',
      );
    if (commitsChecked == 0) {
      b.writeln(
        '  no commits with Saropa-Scan-Manifest trailers are reachable from $rev '
        '(squash/rebase may have dropped the trailers).',
      );
    }
    for (final VerifyIssue i in issues) {
      b.writeln(
        '  ${i.status.name.toUpperCase().padRight(16)} ${i.commit.substring(0, 10)} '
        '${i.file ?? i.step}: ${i.detail}',
      );
    }
    b.writeln(
      hasErrors
          ? 'RESULT: FAILED (manifest/commit content disagrees with what the tool recorded)'
          : hasDrift
              ? 'RESULT: ok, with drift (files edited after the scan commits)'
              : 'RESULT: ok',
    );
    return b.toString();
  }
}

final RegExp _safeId = RegExp(r'^[A-Za-z0-9._-]+$');

Future<VerifyReport> verifyProvenance(
  GitClient git, {
  String rev = 'HEAD',
  int? maxCommits,
}) async {
  final GitResult head = await git.run(<String>[
    'rev-parse',
    '--verify',
    '-q',
    '$rev^{commit}',
  ]);
  if (!head.ok) {
    return VerifyReport(rev, 0, 0, <VerifyIssue>[
      VerifyIssue(
        '0' * 40,
        '-',
        VerifyStatus.manifestMissing,
        'unknown revision "$rev"',
      ),
    ]);
  }
  final String prefix =
      (await git.run(<String>['rev-parse', '--show-prefix'])).stdout.trim();
  final GitResult log = await git.run(<String>[
    'log',
    '--format=%H%x1f%B%x1e',
    '--grep=^Saropa-Scan-Manifest: sha256:',
    if (maxCommits != null) '--max-count=$maxCommits',
    rev,
  ]);
  final List<VerifyIssue> issues = <VerifyIssue>[];
  int commits = 0, files = 0;
  // The log is newest first: blobs the newer scan commits of this history
  // recorded per path. A file whose current blob is the result of a newer scan
  // commit was superseded by the tool itself (same run, later step), not edited.
  final Map<String, Set<String>> newerScanBlobs = <String, Set<String>>{};

  Future<String?> blob(String ref, String path) async {
    final GitResult r = await git.run(<String>[
      'rev-parse',
      '--verify',
      '-q',
      '$ref:$prefix$path',
    ]);
    return r.ok ? r.stdout.trim() : null;
  }

  for (final String rec in log.stdout.split('\u001e')) {
    final int sep = rec.indexOf('\u001f');
    if (sep < 0) continue;
    final String sha = rec.substring(0, sep).trim();
    final String msg = rec.substring(sep + 1);
    final Map<String, List<String>> tr = parseTrailers(msg);
    final String? want = tr['Saropa-Scan-Manifest']?.first;
    final String step = tr['Saropa-Scan-Step']?.first ?? '';
    if (want == null) continue;
    commits++;
    if (!_safeId.hasMatch(step)) {
      issues.add(
        VerifyIssue(
          sha,
          step,
          VerifyStatus.tampered,
          'missing or unsafe Saropa-Scan-Step trailer',
        ),
      );
      continue;
    }
    final String rel = manifestRelPath(step);
    GitResult m = await git.run(<String>['show', '$sha:$prefix$rel']);
    if (!m.ok) {
      issues.add(
        VerifyIssue(
          sha,
          step,
          VerifyStatus.manifestMissing,
          'manifest $rel is not in the commit (it was not committed or was removed)',
        ),
      );
      continue;
    }
    Map<String, dynamic> manifest;
    try {
      manifest = jsonDecode(m.stdout) as Map<String, dynamic>;
    } on Object {
      issues.add(
        VerifyIssue(
          sha,
          step,
          VerifyStatus.tampered,
          'manifest is not valid JSON',
        ),
      );
      continue;
    }
    final String got = computeManifestDigest(manifest);
    if (got != want || manifest['digest'] != want) {
      issues.add(
        VerifyIssue(
          sha,
          step,
          VerifyStatus.tampered,
          'manifest digest $got does not match trailer $want',
        ),
      );
      continue;
    }
    Set<String> hookMod = <String>{};
    final GitResult note = await git.run(<String>[
      'notes',
      '--ref=saropa_scan',
      'show',
      sha,
    ]);
    if (note.ok) {
      try {
        final Object? j = jsonDecode(note.stdout);
        if (j is Map && j['hookModified'] is List) {
          hookMod = (jsonReq<List<dynamic>>(j, 'hookModified'))
              .map((Object? e) => '$e')
              .toSet();
        }
      } on Object {
        // notes are advisory
      }
    }
    final List<MapEntry<String, String>> thisCommitBlobs =
        <MapEntry<String, String>>[];
    for (final Object? fe
        in (jsonOpt<List<dynamic>>(manifest, 'files') ?? <dynamic>[])) {
      final Map<String, dynamic> f = fe as Map<String, dynamic>;
      final String path = '${f['path']}';
      files++;
      final String? want = jsonOpt<String>(f, 'afterBlob');
      if (want == null) {
        issues.add(
          VerifyIssue(
            sha,
            step,
            VerifyStatus.unverifiable,
            'no blob id recorded',
            file: path,
          ),
        );
        continue;
      }
      final String? atCommit = await blob(sha, path);
      if (atCommit == null) {
        issues.add(
          VerifyIssue(
            sha,
            step,
            VerifyStatus.missing,
            'file is not in the scan commit',
            file: path,
          ),
        );
        continue;
      }
      if (atCommit != want) {
        issues.add(
          hookMod.contains(path)
              ? VerifyIssue(
                  sha,
                  step,
                  VerifyStatus.hookModified,
                  'a git hook rewrote this file when the tool committed it',
                  file: path,
                )
              : VerifyIssue(
                  sha,
                  step,
                  VerifyStatus.tampered,
                  'content in the scan commit ($atCommit) differs from the manifest ($want)',
                  file: path,
                ),
        );
        continue;
      }
      thisCommitBlobs.add(MapEntry<String, String>(path, want));
      final String? atRev = await blob(rev, path);
      if (atRev != null &&
          atRev != want &&
          (newerScanBlobs[path]?.contains(atRev) ?? false)) {
        continue; // superseded by a later scan commit; that commit is verified on its own
      }
      if (atRev == null) {
        issues.add(
          VerifyIssue(
            sha,
            step,
            VerifyStatus.drifted,
            'file no longer exists at $rev',
            file: path,
          ),
        );
      } else if (atRev != want) {
        issues.add(
          VerifyIssue(
            sha,
            step,
            VerifyStatus.drifted,
            'modified after the scan commit',
            file: path,
          ),
        );
      }
    }
    for (final MapEntry<String, String> b in thisCommitBlobs) {
      newerScanBlobs.putIfAbsent(b.key, () => <String>{}).add(b.value);
    }
  }
  return VerifyReport(rev, commits, files, issues);
}
