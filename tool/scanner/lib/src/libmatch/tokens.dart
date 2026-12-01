/// Token-level helpers: abstraction levels, k-gram hashing and alignment.
library;

import 'util_model.dart';

/// Retrieval-level (L3) token: locals collapse to `$L`, literals to kinds.
String l3Of(String t) {
  if (t.isEmpty) return t;
  if (t.codeUnitAt(0) == 0x24 /* $ */ && localTokenRe.hasMatch(t)) return r'$L';
  return abstractOf(t);
}

int _fnv(String s) {
  var h = 0x811c9dc5;
  for (var i = 0; i < s.length; i++) {
    h ^= s.codeUnitAt(i);
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h;
}

/// Hash of every k-gram of [toks] (entry i covers `toks[i..i+k)`); -1 when the
/// gram contains a [skip] token.
List<int> gramHashes(List<String> toks, int k, {List<bool>? skip}) {
  final n = toks.length;
  if (n < k) return const <int>[];
  final th = List<int>.generate(n, (i) => _fnv(toks[i]));
  final out = List<int>.filled(n - k + 1, 0);
  for (var i = 0; i + k <= n; i++) {
    var h = 17;
    var skipped = false;
    for (var j = 0; j < k; j++) {
      if (skip != null && skip[i + j]) skipped = true;
      h = (h * 31 + th[i + j]) & 0x3fffffffffff;
    }
    out[i] = skipped ? -1 : h;
  }
  return out;
}

/// Result of aligning two token sequences.
class Alignment {
  Alignment(this.lcs, this.pairs, this.aOnly, this.bOnly);

  /// Length of the longest common subsequence.
  final int lcs;

  /// Matched index pairs `(a, b)` in order.
  final List<(int, int)> pairs;

  /// Contiguous runs of unmatched `a` tokens as `[from, to)`.
  final List<(int, int)> aOnly;

  /// Contiguous runs of unmatched `b` tokens as `[from, to)`.
  final List<(int, int)> bOnly;

  double ratio(int na, int nb) => na + nb == 0 ? 1.0 : 2.0 * lcs / (na + nb);
}

/// Full LCS alignment of two sequences (sizes [na], [nb]) using [eq]; null
/// when the table would be too large.
Alignment? alignTokens(
  int na,
  int nb,
  bool Function(int, int) eq, {
  int maxCells = 400000,
}) {
  if (na * nb > maxCells) return null;
  final w = nb + 1;
  final dp = List<int>.filled((na + 1) * w, 0);
  for (var i = na - 1; i >= 0; i--) {
    for (var j = nb - 1; j >= 0; j--) {
      if (eq(i, j)) {
        dp[i * w + j] = dp[(i + 1) * w + j + 1] + 1;
      } else {
        final x = dp[(i + 1) * w + j];
        final y = dp[i * w + j + 1];
        dp[i * w + j] = x >= y ? x : y;
      }
    }
  }
  final pairs = <(int, int)>[];
  var i = 0;
  var j = 0;
  while (i < na && j < nb) {
    if (eq(i, j) && dp[i * w + j] == dp[(i + 1) * w + j + 1] + 1) {
      pairs.add((i, j));
      i++;
      j++;
    } else if (dp[(i + 1) * w + j] >= dp[i * w + j + 1]) {
      i++;
    } else {
      j++;
    }
  }
  List<(int, int)> runs(int n, int Function((int, int)) pick) {
    final matched = <int>[for (final p in pairs) pick(p)];
    final out = <(int, int)>[];
    var prev = 0;
    for (final m in <int>[...matched, n]) {
      if (m > prev) out.add((prev, m));
      prev = m + 1;
    }
    return out;
  }

  return Alignment(
    pairs.length,
    pairs,
    runs(na, (p) => p.$1),
    runs(nb, (p) => p.$2),
  );
}

/// Size-dependent similarity threshold (see plans/scanner/dupes/03_fuzzy_tuning.md):
/// `S + (1 - S) * c / sqrt(n)`.
double effectiveThreshold(double s, int n, double c) {
  if (n <= 0) return 1.0;
  var g = n / 2 + 0.5;
  for (var i = 0; i < 20; i++) {
    g = 0.5 * (g + n / g);
  }
  final v = s + (1 - s) * c / g;
  return v > 1.0 ? 1.0 : v;
}
