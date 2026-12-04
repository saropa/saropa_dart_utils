/// Sum, count, average for iterable of num. Roadmap #135.
extension NumIterableSumExtensions on Iterable<num> {
  /// Sum of elements.
  /// Audited: 2026-06-12 11:26 EDT
  num get sum => fold<num>(0, (num a, num b) => a + b);

  /// Count of elements.
  /// Audited: 2026-06-12 11:26 EDT
  int get count => toList().length;

  /// Average (mean). Returns null if empty.
  ///
  /// Iterates the source exactly once, so lazy iterables are safe.
  /// Audited: 2026-06-12 11:26 EDT
  double? get average {
    // Materialize once and take BOTH the sum and the count from this copy:
    // summing `this` re-ran a lazy source and could mix two different data sets.
    final List<num> list = toList();
    // Empty has no mean; null avoids returning 0/0 (NaN).
    if (list.isEmpty) return null;
    return list.sum.toDouble() / list.length;
  }
}
