/// Top-K by key, kept in a bounded sorted buffer — roadmap #459.
///
/// (Not a binary heap despite the roadmap title: it holds the k best entries in
/// a list sorted ascending by key and re-sorts on each replacement, which is
/// O(k log k) per replacement but keeps memory at O(k).)
library;

import 'package:collection/collection.dart';

/// Returns the indices of the top [k] elements in [values] by [keyOf].
///
/// Order is NOT guaranteed: when there are more than [k] elements the result is
/// in ascending-key order (smallest of the kept k first); when there are at
/// most [k] it is the original input order. Sort the result yourself if a
/// specific order (e.g. largest first) is required.
/// Audited: 2026-06-12 11:26 EDT
List<int> topKIndices<T>(List<T> values, int k, num Function(T) keyOf) {
  if (values.isEmpty || k < 1) return <int>[];
  // Everything qualifies when there are at most k elements — return all indices.
  if (values.length <= k) return List.generate(values.length, (i) => i);
  // Keep a bounded buffer of the k best (index, key) pairs seen so far, sorted
  // ascending so its front is the current k-th best (the eviction threshold).
  // Holding only k entries keeps memory O(k) rather than sorting all values.
  final List<(int, num)> heap = <(int, num)>[];
  const int rootIndex = 0;
  // The result is a list of indices, so each value is paired with its position.
  for (final (int i, T value) in values.indexed) {
    final num key = keyOf(value);
    final (int, num)? heapMin = heap.firstOrNull;
    if (heap.length < k) {
      // Still filling: accept freely, and sort once it first reaches size k so
      // the smallest sits at the front for the eviction comparisons below.
      heap.add((i, key));
      if (heap.length == k) heap.sort((a, b) => a.$2.compareTo(b.$2));
    } else if (heapMin != null && key > heapMin.$2) {
      // Full and this beats the weakest kept: replace the front and re-sort to
      // restore the smallest-first invariant.
      heap[rootIndex] = (i, key);
      heap.sort((a, b) => a.$2.compareTo(b.$2));
    }
  }
  return heap.map((e) => e.$1).toList();
}
