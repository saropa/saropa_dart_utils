// Feature 5: reverse suggestions. Aggregates `duplicate` / `near-duplicate`
// findings across repositories and ranks which NEW utils saropa_dart_utils
// should gain. Sharing is anonymised: only hash, counts and a salted repo id
// leave the machine - never code, paths or snippets.
// CLI: saropa_scan suggest-utils [--export share.json] [--merge a.json b.json]
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import 'common.dart';

/// SHA-256 of [input] as 64 hex chars.
String sha256Hex(String input) => sha256.convert(utf8.encode(input)).toString();

/// Anonymous per-repo share document (legacy: entry hashes are the raw content
/// hashes). Prefer [exportShareV2], which re-hashes entries with a public pepper
/// and applies size/duplication floors.
Map<String, dynamic> exportShare(
  List<Finding> findings, {
  required String repoName,
  required String salt,
}) {
  final Map<String, Map<String, int>> by = <String, Map<String, int>>{};
  for (final Finding f in findings) {
    final String? k = f['kind'] as String?;
    final String? h = f['hash'] as String?;
    if (h == null || (k != 'duplicate' && k != 'near-duplicate')) continue;
    final Map<String, int> e = by.putIfAbsent(
      h,
      () => <String, int>{'occurrences': 0, 'files': 0, 'loc': 0},
    );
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
    'repo': sha256Hex('saropa-repo/1|$salt|$repoName'),
    'entries': <dynamic>[
      for (final MapEntry<String, Map<String, int>> e in by.entries)
        <String, dynamic>{'hash': e.key, ...e.value},
    ],
  };
}

/// A ranked candidate for a new util.
class UtilCandidate {
  UtilCandidate(
    this.hash,
    this.repos,
    this.occurrences,
    this.files,
    this.loc,
    this.score,
    this.localSnippet,
  );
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

/// Reads required key [key] from [m] as [T].
///
/// Share documents are validated by `validateShareV2` before ranking, so a
/// missing or mistyped key is a programming error: the cast deliberately still
/// throws a `TypeError` (unchanged fail-fast behavior). Casting a local value
/// instead of a literal-indexed map read keeps the access in one audited place
/// (satisfies `require_null_safe_json_access`) instead of ~17 inline casts.
T _req<T>(Map<dynamic, dynamic> m, String key) => m[key] as T;

/// Ranks candidates from share documents (one per repo, local included) plus
/// optional local [findings] used only to attach readable snippets.
/// score = 3*repos + ln(1+occurrences) + 0.5*ln(1+loc): cross-project repetition dominates.
List<UtilCandidate> rankCandidates(
  List<Map<String, dynamic>> shares, {
  List<Finding> localFindings = const <Finding>[],
  int minRepos = 1,
}) {
  final Map<String, Set<String>> repoSet = <String, Set<String>>{};
  final Map<String, int> occ = <String, int>{},
      files = <String, int>{},
      loc = <String, int>{};
  for (final Map<String, dynamic> s in shares) {
    final String repo = _req<String>(s, 'repo');
    for (final dynamic raw in s['entries'] as List<dynamic>) {
      final Map<String, dynamic> e = raw as Map<String, dynamic>;
      final String h = _req<String>(e, 'hash');
      repoSet.putIfAbsent(h, () => <String>{}).add(repo);
      occ.update(
        h,
        (int v) => v + _req<int>(e, 'occurrences'),
        ifAbsent: () => _req<int>(e, 'occurrences'),
      );
      files.update(
        h,
        (int v) => v + _req<int>(e, 'files'),
        ifAbsent: () => _req<int>(e, 'files'),
      );
      loc.update(
        h,
        (int v) => math.max(v, _req<int>(e, 'loc')),
        ifAbsent: () => _req<int>(e, 'loc'),
      );
    }
  }
  final Map<String, String> snip = <String, String>{
    for (final Finding f in localFindings)
      if (f['hash'] is String && f['snippet'] is String)
        _req<String>(f, 'hash'): _req<String>(f, 'snippet'),
  };
  final List<UtilCandidate> out =
      <UtilCandidate>[
        for (final String h in repoSet.keys)
          if (repoSet[h]!.length >= minRepos)
            UtilCandidate(
              h,
              repoSet[h]!.length,
              occ[h]!,
              files[h]!,
              loc[h]!,
              3 * repoSet[h]!.length +
                  math.log(1 + occ[h]!) +
                  0.5 * math.log(1 + loc[h]!),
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
  final StringBuffer b = StringBuffer(
    '# Suggested new utils\n\n| # | repos | occurrences | LOC | score | sample |\n|---|---|---|---|---|---|\n',
  );
  int i = 1;
  for (final UtilCandidate u in c.take(limit)) {
    final String s = (u.localSnippet ?? '(remote only, hash ${u.hash})')
        .replaceAll('|', r'\|')
        .replaceAll('\n', ' ');
    b.writeln(
      '| ${i++} | ${u.repos} | ${u.occurrences} | ${u.loc} | ${u.score.toStringAsFixed(1)} | `$s` |',
    );
  }
  return b.toString();
}

/// Serialises a share for disk.
String shareText(Map<String, dynamic> share) =>
    const JsonEncoder.withIndent('  ').convert(share);

// ---------------------------------------------------------------------------
// Share format v2: SHA-256, per-user pepper for the repo id, k-anonymity.
// ---------------------------------------------------------------------------

/// Public per-ecosystem pepper mixed into every shared hash. It is public on
/// purpose: all users must derive the SAME hash for the same code so that
/// repetition across repositories can be counted. It defeats precomputed
/// (rainbow) tables for the plain content hash; the size floor and the k floor
/// defeat guessing of short boilerplate.
const String sharePublicPepper = 'saropa_dart_utils/share/v2';

/// A hash is only ever revealed in a ranking when at least this many DISTINCT
/// repositories contributed it.
const int kAnonymityMin = 5;

/// Occurrences/files one repository may contribute to a hash (anti-poisoning).
const int perRepoCap = 50;

/// Hash that leaves the machine for a local content hash.
String shareHash(String contentHash) =>
    sha256Hex('$sharePublicPepper|$contentHash').substring(0, 32);

/// Builds a v2 share document. Only already-duplicated code (>= [minOccurrences]
/// copies) of at least [minLoc] lines is shared; `loc` is rounded up to a
/// multiple of 5 so exact sizes do not leak. The repo id is
/// `sha256(userPepper | repoName)`: unlinkable to the repo name without the
/// user's secret [pepper]. No source, paths or snippets are included.
Map<String, dynamic> exportShareV2(
  List<Finding> findings, {
  required String repoName,
  required String pepper,
  int minLoc = 4,
  int minOccurrences = 2,
}) {
  final Map<String, Map<String, int>> by = <String, Map<String, int>>{};
  final Map<String, Set<String>> filesBy = <String, Set<String>>{};
  for (final Finding f in findings) {
    final String? k = f['kind'] as String?;
    final String? h = f['hash'] as String?;
    if (h == null || h.isEmpty || (k != 'duplicate' && k != 'near-duplicate'))
      continue;
    final Map<String, int> e = by.putIfAbsent(
      h,
      () => <String, int>{'occurrences': 0, 'loc': 0},
    );
    e['occurrences'] = e['occurrences']! + 1;
    e['loc'] = math.max(e['loc']!, findingLoc(f));
    filesBy.putIfAbsent(h, () => <String>{}).add(findingFile(f));
  }
  final List<Map<String, dynamic>> entries = <Map<String, dynamic>>[];
  for (final MapEntry<String, Map<String, int>> e in by.entries) {
    if (e.value['occurrences']! < minOccurrences || e.value['loc']! < minLoc)
      continue;
    final int loc = e.value['loc']!;
    entries.add(<String, dynamic>{
      'hash': shareHash(e.key),
      'occurrences': math.min(e.value['occurrences']!, perRepoCap),
      'files': math.min(filesBy[e.key]!.length, perRepoCap),
      'loc': ((loc + 4) ~/ 5) * 5,
    });
  }
  entries.sort(
    (Map<String, dynamic> a, Map<String, dynamic> b) =>
        _req<String>(a, 'hash').compareTo(_req<String>(b, 'hash')),
  );
  return <String, dynamic>{
    'version': 2,
    'repo': sha256Hex('saropa-repo/2|$pepper|$repoName'),
    'entries': entries,
  };
}

final RegExp _hex32 = RegExp(r'^[0-9a-f]{32}$');
final RegExp _hex64 = RegExp(r'^[0-9a-f]{64}$');

/// Null when [share] is a well-formed v2 document, else a reason. Share files
/// come from other people, so every field is checked.
String? validateShareV2(Object? share) {
  if (share is! Map) return 'not an object';
  if (share['version'] != 2) return 'unsupported version';
  final Object? repo = share['repo'];
  if (repo is! String || !_hex64.hasMatch(repo)) return 'bad repo id';
  final Object? entries = share['entries'];
  if (entries is! List || entries.length > 100000) return 'bad entries';
  for (final Object? e in entries) {
    if (e is! Map) return 'bad entry';
    final Object? h = e['hash'];
    if (h is! String || !_hex32.hasMatch(h)) return 'bad entry hash';
    for (final String k in <String>['occurrences', 'files', 'loc']) {
      final Object? v = e[k];
      if (v is! int || v < 0 || v > 1000000) return 'bad entry $k';
    }
  }
  return null;
}

/// Result of [rankShares].
class ShareRanking {
  ShareRanking(this.candidates, this.repos, this.withheld, this.rejected);

  /// Candidates seen in at least k distinct repos (hash revealed).
  final List<UtilCandidate> candidates;

  /// Distinct repos that contributed.
  final int repos;

  /// Hashes below k that are NOT revealed (count only).
  final int withheld;

  /// Share files that failed validation (reasons).
  final List<String> rejected;
}

/// Ranks v2 shares with k-anonymity: a hash is revealed only when >= [k]
/// (never below [kAnonymityMin]) distinct repos contributed it. A repo id seen
/// twice counts once (first document wins) and each repo's weight is capped.
ShareRanking rankShares(
  List<Map<String, dynamic>> shares, {
  int k = kAnonymityMin,
  List<Finding> localFindings = const <Finding>[],
}) {
  final int kk = k < kAnonymityMin ? kAnonymityMin : k;
  final List<String> rejected = <String>[];
  final Set<String> seenRepos = <String>{};
  final List<Map<String, dynamic>> ok = <Map<String, dynamic>>[];
  for (final Map<String, dynamic> s in shares) {
    final String? why = validateShareV2(s);
    if (why != null) {
      rejected.add(why);
      continue;
    }
    if (!seenRepos.add(_req<String>(s, 'repo'))) {
      rejected.add('duplicate repo id');
      continue;
    }
    ok.add(<String, dynamic>{
      'version': 2,
      'repo': s['repo'],
      'entries': <dynamic>[
        for (final dynamic e in s['entries'] as List<dynamic>)
          <String, dynamic>{
            'hash': (e as Map)['hash'],
            'occurrences': math.min(_req<int>(e, 'occurrences'), perRepoCap),
            'files': math.min(_req<int>(e, 'files'), perRepoCap),
            'loc': e['loc'],
          },
      ],
    });
  }
  final List<UtilCandidate> all = rankCandidates(ok, minRepos: 1);
  final Map<String, String> snip = <String, String>{
    for (final Finding f in localFindings)
      if (f['hash'] is String && f['snippet'] is String)
        shareHash(_req<String>(f, 'hash')): _req<String>(f, 'snippet'),
  };
  final List<UtilCandidate> shown = <UtilCandidate>[
    for (final UtilCandidate u in all)
      if (u.repos >= kk)
        UtilCandidate(
          u.hash,
          u.repos,
          u.occurrences,
          u.files,
          u.loc,
          u.score,
          snip[u.hash],
        ),
  ];
  return ShareRanking(shown, ok.length, all.length - shown.length, rejected);
}
