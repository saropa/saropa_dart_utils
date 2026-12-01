/// Pair verification shared by the run finder and the function-level pass.
library;

import 'dart:typed_data';

import 'abstraction.dart';
import 'lcs.dart';
import 'options.dart';

/// Outcome of verifying one candidate pair.
class Verdict {
  const Verdict(this.s, this.edits, this.maxInsert);
  final double s;
  final int edits;
  final int maxInsert;
}

/// Verifies a[a0,a1) against b[b0,b1). Returns null when the pair cannot reach
/// the floor (similarity [floor] adjusted for size) or has too long a gap.
Verdict? verifyPair(
  Int32List a,
  int a0,
  int a1,
  Int32List b,
  int b0,
  int b1,
  CloneOptions o, {
  required double floor,
  required int maxGap,
}) {
  final n = a1 - a0, m = b1 - b0;
  if (n == 0 || m == 0) return null;
  final mn = n < m ? n : m;
  final thr = o.effectiveSimilarity(mn, floor);
  // length-ratio prefilter: 2*min/(n+m) is an upper bound of the ratio
  if (2 * mn / (n + m) < thr) return null;
  final al = align(a, a0, a1, b, b0, b1, floor: thr);
  var s = al.ratio;
  var maxIns = al.maxInsertRun;
  if (s < thr && !o.callOrderSignificant) {
    final bag = bagRatio(a, a0, a1, b, b0, b1) * 0.9;
    if (bag >= thr) {
      s = bag;
      maxIns = 0;
    }
  }
  if (s < thr) return null;
  if (maxIns > maxGap) return null;
  if (s < 0.9999 && o.chanceMargin > 0) {
    // Cross-check at statement granularity: a few changed tokens touch few
    // statements, whereas two runs that merely share a small vocabulary
    // (every statement a different one) look similar token-wise only.
    final sa = segmentHashes(a, a0, a1), sb = segmentHashes(b, b0, b1);
    if (sa.isNotEmpty && sb.isNotEmpty) {
      final l = lcsLength(sa, 0, sa.length, sb, 0, sb.length, floor: 0.3);
      final segRatio = 2 * l / (sa.length + sb.length);
      if (segRatio < s - o.chanceMargin) return null;
    }
  }
  return Verdict(s, al.edits, maxIns);
}
