/// Parent-explains-child subsumption over an interval tree (plan 01 4.3).
library;

import '../clone_models.dart';
import 'options.dart';

/// Static augmented interval tree: "which intervals contain [lo, hi]?".
class IntervalTree<T> {
  IntervalTree(List<(int, int, T)> items) {
    items.sort((a, b) {
      final d = a.$1.compareTo(b.$1);
      return d != 0 ? d : b.$2.compareTo(a.$2);
    });
    _start = [for (final i in items) i.$1];
    _end = [for (final i in items) i.$2];
    _val = [for (final i in items) i.$3];
    _max = List<int>.filled(items.length, 0);
    _build(0, items.length - 1);
  }

  late final List<int> _start;
  late final List<int> _end;
  late final List<T> _val;
  late final List<int> _max;

  int _build(int lo, int hi) {
    if (lo > hi) return -1 << 30;
    final mid = (lo + hi) >> 1;
    var m = _end[mid];
    final l = _build(lo, mid - 1);
    final r = _build(mid + 1, hi);
    if (l > m) m = l;
    if (r > m) m = r;
    _max[mid] = m;
    return m;
  }

  /// Values of all intervals with start <= [lo] and end >= [hi].
  void containing(int lo, int hi, void Function(T) visit) =>
      _query(0, _start.length - 1, lo, hi, visit);

  void _query(int a, int b, int lo, int hi, void Function(T) visit) {
    if (a > b) return;
    final mid = (a + b) >> 1;
    if (_max[mid] < hi) return;
    _query(a, mid - 1, lo, hi, visit);
    if (_start[mid] <= lo) {
      if (_end[mid] >= hi) visit(_val[mid]);
      _query(mid + 1, b, lo, hi, visit);
    }
  }
}

int _kindRank(BlockKind k) => switch (k) {
      BlockKind.function => 2,
      BlockKind.statements => 1,
      BlockKind.expression => 0,
    };

/// Marks clusters explained by a bigger cluster and returns the reported
/// roots (explained clusters are kept as `children`, never deleted).
///
/// C is explained by P when at least `explainRatio` of C's members lie inside
/// P's members and `occ(C) <= occ(P) * (1 + slack)`. Otherwise, when C still
/// sits inside P but has more occurrences, C is `independent`.
List<CloneCluster> subsumeClusters(
  List<CloneCluster> clusters,
  CloneOptions o,
) {
  final n = clusters.length;
  if (n < 2) return List<CloneCluster>.of(clusters);
  // Total order, bigger first: avg tokens, kind, occurrences, index.
  final order = List<int>.generate(n, (i) => i)
    ..sort((a, b) {
      final ca = clusters[a], cb = clusters[b];
      var d = cb.avgTokens.compareTo(ca.avgTokens);
      if (d != 0) return d;
      d = _kindRank(cb.blocks.first.kind)
          .compareTo(_kindRank(ca.blocks.first.kind));
      if (d != 0) return d;
      d = cb.occurrences.compareTo(ca.occurrences);
      return d != 0 ? d : a.compareTo(b);
    });
  final rank = List<int>.filled(n, 0);
  for (var r = 0; r < n; r++) {
    rank[order[r]] = r;
  }
  final byFile = <String, List<(int, int, int)>>{};
  for (var ci = 0; ci < n; ci++) {
    for (final b in clusters[ci].blocks) {
      byFile.putIfAbsent(b.file, () => []).add((b.offset, b.end, ci));
    }
  }
  final trees = {
    for (final e in byFile.entries) e.key: IntervalTree<int>(e.value),
  };
  for (final ci in order) {
    final c = clusters[ci];
    final hit = <int, Set<int>>{};
    for (var mi = 0; mi < c.blocks.length; mi++) {
      final b = c.blocks[mi];
      trees[b.file]!.containing(b.offset, b.end, (pi) {
        if (pi != ci && rank[pi] < rank[ci]) {
          hit.putIfAbsent(pi, () => <int>{}).add(mi);
        }
      });
    }
    int? best;
    int? container;
    final keys = hit.keys.toList()..sort((a, b) => rank[b].compareTo(rank[a]));
    for (final pi in keys) {
      final frac = hit[pi]!.length / c.occurrences;
      if (frac < o.explainRatio) continue;
      final p = clusters[pi];
      if (c.occurrences <= p.occurrences * (1 + o.explainSlack)) {
        best = pi; // nearest (smallest) qualifying parent wins
        break;
      }
      container ??= pi;
    }
    if (best != null) {
      c.parent = clusters[best];
      clusters[best].children.add(c);
    } else if (container != null) {
      c.independent = true;
      c.container = clusters[container];
    }
  }
  return [
    for (final i in order)
      if (clusters[i].parent == null) clusters[i],
  ];
}
