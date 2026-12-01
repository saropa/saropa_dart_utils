/// `explain-cluster` : token alignment between two clone blocks, with each
/// difference classified by cause, plus the similarity arithmetic.
library;

import '../normalize/normalize.dart';

/// Why two aligned token positions differ.
enum DiffCause { identifier, literal, operator, structure, extra }

class TokenDiff {
  TokenDiff(this.cause, this.a, this.b, this.indexA, this.indexB);
  final DiffCause cause;

  /// Token on side A / B (null = absent on that side).
  final String? a;
  final String? b;
  final int indexA;
  final int indexB;
  @override
  String toString() => '${cause.name}: ${a ?? '-'} | ${b ?? '-'}';
}

class ClusterAlignment {
  ClusterAlignment(this.matched, this.diffs, this.lenA, this.lenB);
  final int matched;
  final List<TokenDiff> diffs;
  final int lenA;
  final int lenB;

  /// Dice similarity of the LCS: 2*matched / (lenA+lenB).
  double get similarity => lenA + lenB == 0 ? 1 : 2 * matched / (lenA + lenB);

  Map<DiffCause, int> get byCause {
    final m = <DiffCause, int>{};
    for (final d in diffs) {
      m[d.cause] = (m[d.cause] ?? 0) + 1;
    }
    return m;
  }

  /// Holes a human would parameterise: positions where only a literal or
  /// identifier differs (anti-unification candidates), grouped by value pair.
  Map<String, int> get inferredHoles {
    final m = <String, int>{};
    for (final d in diffs) {
      if (d.cause == DiffCause.literal || d.cause == DiffCause.identifier) {
        m['${d.a} -> ${d.b}'] = (m['${d.a} -> ${d.b}'] ?? 0) + 1;
      }
    }
    return m;
  }

  String explainSimilarity() {
    final c = byCause.entries.map((e) => '${e.value} ${e.key.name}').join(', ');
    return 'similarity ${(similarity * 100).toStringAsFixed(1)}% = 2*$matched/($lenA+$lenB); '
        '${diffs.length} differing tokens${c.isEmpty ? '' : ' ($c)'}';
  }
}

/// Aligns token slices `[aFrom,aTo)` and `[bFrom,bTo)` by LCS on [CanonToken.text]
/// (O(n*m); only run for the one cluster the user asked about).
ClusterAlignment alignTokens(List<CanonToken> a, List<CanonToken> b) =>
    alignTexts(
      <String>[for (final t in a) t.text],
      <String>[for (final t in b) t.text],
    );

/// Same as [alignTokens] over plain token texts (used by clones/ tokens, which
/// are not [CanonToken]s).
ClusterAlignment alignTexts(List<String> a, List<String> b) {
  final n = a.length, m = b.length;
  final dp = List.generate(n + 1, (_) => List.filled(m + 1, 0));
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      dp[i][j] = a[i] == b[j]
          ? dp[i + 1][j + 1] + 1
          : (dp[i + 1][j] >= dp[i][j + 1] ? dp[i + 1][j] : dp[i][j + 1]);
    }
  }
  final diffs = <TokenDiff>[];
  var i = 0, j = 0, matched = 0;
  final ra = <int>[], rb = <int>[];
  void flush() {
    final k = ra.length < rb.length ? ra.length : rb.length;
    for (var x = 0; x < k; x++) {
      diffs.add(
        TokenDiff(_cause(a[ra[x]], b[rb[x]]), a[ra[x]], b[rb[x]], ra[x], rb[x]),
      );
    }
    for (var x = k; x < ra.length; x++) {
      diffs.add(TokenDiff(DiffCause.extra, a[ra[x]], null, ra[x], -1));
    }
    for (var x = k; x < rb.length; x++) {
      diffs.add(TokenDiff(DiffCause.extra, null, b[rb[x]], -1, rb[x]));
    }
    ra.clear();
    rb.clear();
  }

  while (i < n && j < m) {
    if (a[i] == b[j]) {
      flush();
      matched++;
      i++;
      j++;
    } else if (dp[i + 1][j] >= dp[i][j + 1]) {
      ra.add(i++);
    } else {
      rb.add(j++);
    }
  }
  while (i < n) {
    ra.add(i++);
  }
  while (j < m) {
    rb.add(j++);
  }
  flush();
  return ClusterAlignment(matched, diffs, n, m);
}

final RegExp _id = RegExp(r'^[\$A-Za-z_][\$\w]*$');
const Set<String> _lit = {'STR', 'STRI', 'INT', 'DBL'};

DiffCause _cause(String x, String y) {
  bool lit(String s) => _lit.contains(s) || RegExp(r'^[0-9"\x27]').hasMatch(s);
  if (lit(x) && lit(y)) return DiffCause.literal;
  if (_id.hasMatch(x) && _id.hasMatch(y)) return DiffCause.identifier;
  if (!_id.hasMatch(x) &&
      !_id.hasMatch(y) &&
      !lit(x) &&
      !lit(y) &&
      x.length <= 3 &&
      y.length <= 3 &&
      !'()[]{};,'.contains(x) &&
      !'()[]{};,'.contains(y)) {
    return DiffCause.operator;
  }
  return DiffCause.structure;
}
