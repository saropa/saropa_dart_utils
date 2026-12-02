/// Banded token LCS: the user-facing similarity verifier and aligner.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Result of aligning two code sequences.
class Alignment {
  Alignment(this.n, this.m, this.lcs, this.maxInsertRun, this.ops);

  final int n;
  final int m;
  final int lcs;

  /// Longest net contiguous insertion/deletion between two matches.
  final int maxInsertRun;

  /// Edit script (0 match, 1 only in A, 2 only in B), or null when the
  /// traceback was not requested.
  final Uint8List? ops;

  /// `2 * LCS / (n + m)`.
  double get ratio => n + m == 0 ? 1.0 : 2 * lcs / (n + m);

  /// Token edits where a replacement counts as one edit.
  int get edits => math.max(n - lcs, m - lcs);
}

int _band(int n, int m, double s) {
  final tot = (1 - s) * (n + m);
  return math.max(2, ((tot - (n - m).abs()) / 2).ceil() + 2);
}

/// LCS length of a[a0,a1) and b[b0,b1) restricted to a diagonal band sized
/// for similarity [floor]. Always a lower bound of the true LCS.
int lcsLength(
  Int32List a,
  int a0,
  int a1,
  Int32List b,
  int b0,
  int b1, {
  double floor = 0.5,
}) =>
    _run(a, a0, a1, b, b0, b1, floor, false).lcs;

/// Banded alignment with traceback.
Alignment align(
  Int32List a,
  int a0,
  int a1,
  Int32List b,
  int b0,
  int b1, {
  double floor = 0.5,
}) =>
    _run(a, a0, a1, b, b0, b1, floor, true);

Alignment _run(
  Int32List a,
  int a0,
  int a1,
  Int32List b,
  int b0,
  int b1,
  double floor,
  bool trace,
) {
  final n = a1 - a0, m = b1 - b0;
  if (n == 0 || m == 0) {
    return Alignment(n, m, 0, math.max(n, m), trace ? Uint8List(0) : null);
  }
  final band = _band(n, m, floor);
  final dmin = math.min(0, m - n) - band;
  final dmax = math.max(0, m - n) + band;
  final w = dmax - dmin + 1;
  // cell(i, k): j = i + dmin + k
  final rows = trace ? n + 1 : 2;
  final dp = trace ? Uint16List(rows * w) : Uint16List(2 * w);
  var cur = 0;
  int at(int i, int k) => trace ? i * w + k : ((i & 1) * w + k);
  for (var i = 1; i <= n; i++) {
    final ai = a[a0 + i - 1];
    final kLo = math.max(0, 1 - i - dmin);
    final kHi = math.min(w - 1, m - i - dmin);
    // clear the row (two-row mode reuses memory)
    if (!trace) {
      for (var k = 0; k < w; k++) {
        dp[at(i, k)] = 0;
      }
    }
    for (var k = kLo; k <= kHi; k++) {
      final j = i + dmin + k;
      int v;
      if (ai == b[b0 + j - 1]) {
        v = (i > 1 ? dp[at(i - 1, k)] : 0) + 1;
      } else {
        final up = (i > 1 && k + 1 < w) ? dp[at(i - 1, k + 1)] : 0;
        final left = k > 0 ? dp[at(i, k - 1)] : 0;
        v = up > left ? up : left;
      }
      dp[at(i, k)] = v;
    }
    cur = i;
  }
  // value at (n, m): k = m - n - dmin
  final kEnd = m - n - dmin;
  final lcs = dp[at(cur, kEnd)];
  if (!trace) return Alignment(n, m, lcs, 0, null);
  // traceback
  final ops = <int>[];
  var i = n, j = m;
  while (i > 0 || j > 0) {
    if (i == 0) {
      ops.add(2);
      j--;
      continue;
    }
    if (j == 0) {
      ops.add(1);
      i--;
      continue;
    }
    final k = j - i - dmin;
    if (k < 0 || k >= w) {
      // left the band (only possible via the zero fill): finish greedily
      if (i >= j) {
        ops.add(1);
        i--;
      } else {
        ops.add(2);
        j--;
      }
      continue;
    }
    final v = dp[at(i, k)];
    if (a[a0 + i - 1] == b[b0 + j - 1] &&
        v == (i > 1 ? dp[at(i - 1, k)] : 0) + 1) {
      ops.add(0);
      i--;
      j--;
    } else {
      final up = (i > 1 && k + 1 < w) ? dp[at(i - 1, k + 1)] : 0;
      final left = k > 0 ? dp[at(i, k - 1)] : 0;
      if (up >= left) {
        ops.add(1);
        i--;
      } else {
        ops.add(2);
        j--;
      }
    }
  }
  final script = Uint8List(ops.length);
  for (var x = 0; x < ops.length; x++) {
    script[x] = ops[ops.length - 1 - x];
  }
  var maxRun = 0, da = 0, db = 0;
  void flush() {
    final r = (da - db).abs();
    if (r > maxRun) maxRun = r;
    da = 0;
    db = 0;
  }

  for (final o in script) {
    if (o == 0) {
      flush();
    } else if (o == 1) {
      da++;
    } else {
      db++;
    }
  }
  flush();
  return Alignment(n, m, lcs, maxRun, script);
}

/// Multiset (bag) overlap ratio; used when call order is not significant.
double bagRatio(Int32List a, int a0, int a1, Int32List b, int b0, int b1) {
  final cnt = <int, int>{};
  for (var i = a0; i < a1; i++) {
    cnt[a[i]] = (cnt[a[i]] ?? 0) + 1;
  }
  var shared = 0;
  for (var j = b0; j < b1; j++) {
    final c = cnt[b[j]];
    if (c != null && c > 0) {
      shared++;
      cnt[b[j]] = c - 1;
    }
  }
  final tot = (a1 - a0) + (b1 - b0);
  return tot == 0 ? 1.0 : 2 * shared / tot;
}
