/// Fuzzy layer: MinHash (k=64) over the set of descendants' L2 hashes, banded LSH
/// (16 bands x 4 rows) to find near-miss pairs the exact index cannot see.
library;

import 'ulf_index.dart';

class FuzzyPair {
  FuzzyPair(this.a, this.b, this.jaccard, this.exact);
  final int a, b;
  final double jaccard;
  final bool exact;
}

class FuzzyResult {
  int nodes = 0;
  int candidatePairs = 0;
  int skippedBigBuckets = 0;
  int exactPairs = 0; // equal L2 hash (what the exact index finds), non-nested
  int nearPairs = 0; // est. Jaccard >= threshold but L2 differs
  int nearMaximal = 0; // near pairs not explained by a near/exact parent pair
  int exactMaximal = 0;
  final List<FuzzyPair> examples = <FuzzyPair>[];
  double threshold = 0.7;
}

FuzzyResult fuzzyScan(
  UlfIndex ix, {
  double threshold = 0.7,
  int bucketCap = 80,
  int examples = 12,
}) {
  final t = ix.table;
  final h = ix.corpus.hasher;
  final res = FuzzyResult()..threshold = threshold;
  final ids = h.sigOf.keys.toList()..sort();
  res.nodes = ids.length;
  final pool = h.sigPool;
  final n = t.length;

  bool related(int a, int b) {
    if (t.file[a] != t.file[b]) return false;
    final sa = t.start[a], ea = t.end[a], sb = t.start[b], eb = t.end[b];
    return sa < eb && sb < ea; // overlap => nested or identical
  }

  final seen = <int>{};
  final near = <int>{};
  final exact = <int>{};
  for (var band = 0; band < 16; band++) {
    final buckets = <int, List<int>>{};
    for (final id in ids) {
      final o = h.sigOf[id]! + band * 4;
      var k = 0x9E3779B97F4A7C15;
      for (var r = 0; r < 4; r++) {
        k = (k ^ pool[o + r]) * 0x100000001b3;
        k ^= k >>> 29;
      }
      (buckets[k] ??= <int>[]).add(id);
    }
    for (final b in buckets.values) {
      if (b.length < 2) continue;
      if (b.length > bucketCap) {
        res.skippedBigBuckets++;
        continue;
      }
      for (var i = 0; i < b.length; i++) {
        for (var j = i + 1; j < b.length; j++) {
          final a = b[i], c = b[j];
          final key = a * n + c;
          if (!seen.add(key)) continue;
          res.candidatePairs++;
          if (t.kind[a] != t.kind[c] || related(a, c)) continue;
          var m = 0;
          final oa = h.sigOf[a]!, oc = h.sigOf[c]!;
          for (var q = 0; q < 64; q++) {
            if (pool[oa + q] == pool[oc + q]) m++;
          }
          final jac = m / 64.0;
          if (jac < threshold) continue;
          final isExact = t.lo(a, 2) == t.lo(c, 2) && t.hi(a, 2) == t.hi(c, 2);
          if (isExact) {
            exact.add(key);
          } else {
            near.add(key);
          }
        }
      }
    }
  }
  res.exactPairs = exact.length;
  res.nearPairs = near.length;
  bool inSet(Set<int> s, int a, int b) {
    if (a < 0 || b < 0) return false;
    final x = a < b ? a : b, y = a < b ? b : a;
    return s.contains(x * n + y);
  }

  final pairs = <FuzzyPair>[];
  for (final k in near) {
    final a = k ~/ n, c = k % n;
    final pa = t.parent[a], pc = t.parent[c];
    if (inSet(near, pa, pc) || inSet(exact, pa, pc)) continue;
    res.nearMaximal++;
    var m = 0;
    final oa = h.sigOf[a]!, oc = h.sigOf[c]!;
    for (var q = 0; q < 64; q++) {
      if (pool[oa + q] == pool[oc + q]) m++;
    }
    pairs.add(FuzzyPair(a, c, m / 64.0, false));
  }
  for (final k in exact) {
    final a = k ~/ n, c = k % n;
    if (!(inSet(exact, t.parent[a], t.parent[c]))) res.exactMaximal++;
  }
  pairs.sort((x, y) {
    final sx = x.jaccard * (t.tokens[x.a] + t.tokens[x.b]);
    final sy = y.jaccard * (t.tokens[y.a] + t.tokens[y.b]);
    return sy.compareTo(sx);
  });
  res.examples.addAll(pairs.take(examples));
  return res;
}

String fuzzyReport(UlfIndex ix, FuzzyResult r) {
  final sb = StringBuffer();
  sb.writeln(
    'fuzzy (MinHash k=64, LSH 16x4, est. Jaccard >= ${r.threshold}): sig-nodes=${r.nodes} '
    'candidatePairs=${r.candidatePairs} skippedBigBuckets=${r.skippedBigBuckets}',
  );
  sb.writeln(
    '  exact-only (equal L2 hash, non-nested): ${r.exactPairs} pairs (${r.exactMaximal} maximal)',
  );
  sb.writeln(
    '  EXTRA near-miss (L2 differs): ${r.nearPairs} pairs (${r.nearMaximal} maximal)',
  );
  for (final p in r.examples) {
    sb.writeln(
      '  J~${p.jaccard.toStringAsFixed(2)} tok=${ix.table.tokens[p.a]}/${ix.table.tokens[p.b]} '
      '${ix.corpus.hasher.kindName(ix.table.kind[p.a])}',
    );
    sb.writeln('     ${ix.corpus.where(p.a)}');
    sb.writeln('     ${ix.corpus.where(p.b)}');
  }
  return sb.toString();
}
