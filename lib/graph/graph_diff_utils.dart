/// Graph diff (added/removed/changed edges) — roadmap #553.
library;

import 'graph_utils.dart';

/// Compares two adjacency lists; returns (added edges, removed edges). Edges are (from, to).
/// Audited: 2026-06-12 11:26 EDT
(List<(int, int)> added, List<(int, int)> removed) graphEdgeDiff(
  Adjacency before,
  Adjacency after,
) {
  // Flatten each adjacency list into a set of directed (from, to) edge pairs so
  // the diff reduces to plain set subtraction, regardless of neighbor ordering.
  final Set<(int, int)> b = <(int, int)>{};
  // The list position is the edge's source vertex.
  for (final (int i, List<int> targets) in before.indexed) {
    for (final int j in targets) {
      b.add((i, j));
    }
  }
  final Set<(int, int)> a = <(int, int)>{};
  // Same flattening for the new graph.
  for (final (int i, List<int> targets) in after.indexed) {
    for (final int j in targets) {
      a.add((i, j));
    }
  }
  // Added = in after but not before; removed = in before but not after.
  return (a.difference(b).toList(), b.difference(a).toList());
}
