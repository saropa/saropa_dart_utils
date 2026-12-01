/// Greedy set cover approximation — roadmap #447.
library;

/// Returns subset of indices into [sets] that covers [universe].
/// [sets] is list of sets; [universe] is the full set of elements to cover.
/// Audited: 2026-06-12 11:26 EDT
List<int> greedySetCover(List<Set<Object>> sets, Set<Object> universe) {
  final Set<Object> remaining = Set<Object>.of(universe);
  final List<int> cover = <int>[];
  while (remaining.isNotEmpty) {
    int best = -1;
    int bestCount = 0;
    // Pick the set adding the most uncovered elements; its index is the answer,
    // so iterate index and set together.
    for (final (int i, Set<Object> candidate) in sets.indexed) {
      final int count = candidate.intersection(remaining).length;
      if (count > bestCount) {
        bestCount = count;
        best = i;
      }
    }
    if (best < 0) break;
    cover.add(best);
    remaining.removeAll(sets[best]);
  }
  return cover;
}
