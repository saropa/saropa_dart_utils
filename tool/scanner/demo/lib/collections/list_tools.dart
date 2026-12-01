/// List and iterable helpers.
library;

/// Count of strictly positive numbers.
int positives(List<int> xs) {
  // DEMO: expect iterable.countWhere
  return xs.where((x) => x > 0).length;
}

/// Flattens one level of nesting.
Iterable<int> flat(List<List<int>> rows) {
  // DEMO: expect iterable.flatten
  return rows.expand((r) => r);
}

/// Sum of a non-empty list.
int total(List<int> xs) {
  // DEMO: expect iterable.sumBy
  return xs.reduce((a, b) => a + b);
}

/// True when every wanted id is present.
bool hasAll(List<int> wanted, List<int> have) {
  // DEMO: expect iterable.containsAll
  return wanted.every((w) => have.contains(w));
}

/// Collects non-null values.
List<int> collect(List<int?> raw) {
  final out = <int>[];
  for (final r in raw) {
    // DEMO: expect list.addNotNull
    if (r != null) out.add(r);
  }
  return out;
}

/// NEGATIVE: a custom container that has isEmpty/last of its own.
class Ring {
  Ring(this.items);
  final List<int> items;
  bool get isEmpty => items.isEmpty;
  bool get isNotEmpty => items.isNotEmpty;

  /// Intentionally different semantics: wraps around, not lastOrNull.
  int? peekFirstOrLast(bool wrap) {
    // DEMO: negative
    return isNotEmpty ? items.first : null;
  }
}
