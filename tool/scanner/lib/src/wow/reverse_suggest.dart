// Feature 5: reverse suggestions. Aggregates `duplicate` / `near-duplicate`
// findings across repositories and ranks which NEW utils saropa_dart_utils
// should gain. Sharing is anonymised: only hash, counts and a salted repo id
// leave the machine - never code, paths or snippets.
// CLI: saropa_scan suggest-utils [--export share.json] [--merge a.json b.json]
import 'dart:convert';
import 'dart:math' as math;

import 'common.dart';

/// Anonymous per-repo share document.
Map<String, dynamic> exportShare(List<Finding> findings, {required String repoName, required String salt}) {
  final Map<String, Map<String, int>> by = <String, Map<String, int>>{};
  for (final Finding f in findings) {
    final String? k = f['kind'] as String?;
    final String? h = f['hash'] as String?;
    if (h == null || (k != 'duplicate' && k != 'near-duplicate')) continue;
    final Map<String, int> e = by.putIfAbsent(h, () => <String, int>{'occurrences': 0, 'files': 0, 'loc': 0});
    e['occurrences'] = e['occurrences']! + 1;
    e['loc'] = math.max(e['loc']!, findingLoc(f));
  }
  // distinct file count per hash
  for (final String h in by.keys) {
    by[h]!['files'] = findings
        .where((Finding f) => f['hash'] == h)
        .map(findingFile)
        .toSet()
        .length;
  }
  return <String, dynamic>{
    'version': 1,
    'repo': fnv1a64Hex('$salt|$repoName'),
    'entries': <dynamic>[
      for (final MapEntry<String, Map<String, int>> e in by.entries) <String, dynamic>{'hash': e.key, ...e.value},
    ],
  };
}

/// A ranked candidate for a new util.
class UtilCandidate {
  UtilCandidate(this.hash, this.repos, this.occurrences, this.files, this.loc, this.score, this.localSnippet);
  final String hash;
  final int repos;
  final int occurrences;
  final int files;
  final int loc;
  final double score;

  /// Snippet from a LOCAL finding only (null if only seen in remote shares).
  final String? localSnippet;
  Map<String, dynamic> toJson() => <String, dynamic>{
    'hash': hash,
    'repos': repos,
    'occurrences': occurrences,
    'files': files,
    'loc': loc,
    'score': double.parse(score.toStringAsFixed(2)),
    if (localSnippet != null) 'snippet': localSnippet,
  };
}

/// Ranks candidates from share documents (one per repo, local included) plus
/// optional local [findings] used only to attach readable snippets.
/// score = 3*repos + ln(1+occurrences) + 0.5*ln(1+loc): cross-project repetition dominates.
List<UtilCandidate> rankCandidates(List<Map<String, dynamic>> shares, {List<Finding> localFindings = const <Finding>[], int minRepos = 1}) {
  final Map<String, Set<String>> repoSet = <String, Set<String>>{};
  final Map<String, int> occ = <String, int>{}, files = <String, int>{}, loc = <String, int>{};
  for (final Map<String, dynamic> s in shares) {
    final String repo = s['repo'] as String;
    for (final dynamic raw in s['entries'] as List<dynamic>) {
      final Map<String, dynamic> e = raw as Map<String, dynamic>;
      final String h = e['hash'] as String;
      repoSet.putIfAbsent(h, () => <String>{}).add(repo);
      occ.update(h, (int v) => v + (e['occurrences'] as int), ifAbsent: () => e['occurrences'] as int);
      files.update(h, (int v) => v + (e['files'] as int), ifAbsent: () => e['files'] as int);
      loc.update(h, (int v) => math.max(v, e['loc'] as int), ifAbsent: () => e['loc'] as int);
    }
  }
  final Map<String, String> snip = <String, String>{
    for (final Finding f in localFindings)
      if (f['hash'] is String && f['snippet'] is String) f['hash'] as String: f['snippet'] as String,
  };
  final List<UtilCandidate> out = <UtilCandidate>[
    for (final String h in repoSet.keys)
      if (repoSet[h]!.length >= minRepos)
        UtilCandidate(
          h,
          repoSet[h]!.length,
          occ[h]!,
          files[h]!,
          loc[h]!,
          3 * repoSet[h]!.length + math.log(1 + occ[h]!) + 0.5 * math.log(1 + loc[h]!),
          snip[h],
        ),
  ]..sort((UtilCandidate a, UtilCandidate b) {
    final int c = b.score.compareTo(a.score);
    return c != 0 ? c : a.hash.compareTo(b.hash);
  });
  return out;
}

/// Markdown report of the top [limit] candidates.
String renderCandidates(List<UtilCandidate> c, {int limit = 20}) {
  final StringBuffer b = StringBuffer('# Suggested new utils\n\n| # | repos | occurrences | LOC | score | sample |\n|---|---|---|---|---|---|\n');
  int i = 1;
  for (final UtilCandidate u in c.take(limit)) {
    final String s = (u.localSnippet ?? '(remote only, hash ${u.hash})').replaceAll('|', r'\|').replaceAll('\n', ' ');
    b.writeln('| ${i++} | ${u.repos} | ${u.occurrences} | ${u.loc} | ${u.score.toStringAsFixed(1)} | `$s` |');
  }
  return b.toString();
}

/// Serialises a share for disk.
String shareText(Map<String, dynamic> share) => const JsonEncoder.withIndent('  ').convert(share);
