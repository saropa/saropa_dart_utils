/// Shared frequency counting for the `mostOccurrences()`,
/// `leastOccurrences()`, `topOccurrence()` and `countBy()` helpers.
///
/// Lives under `lib/src` so it stays out of the public API.
library;

import 'dart:collection';

// One fixed hash for every NaN: NaN values with different bit patterns must
// land in the same bucket, so the hash cannot depend on the value itself.
const int _nanHash = 0x7ff80000;

/// Returns an empty insertion-ordered map whose keys treat every
/// `double.nan` as one key.
///
/// Use it for any map keyed by caller data that may hold NaN (frequency
/// counts, `groupBy`). A default map stores each NaN as a separate key that
/// can never be looked up again, so reading its `entries` throws a
/// [TypeError]. Custom equality only differs from the default for NaN.
Map<K, V> nanSafeMap<K, V>() => LinkedHashMap<K, V>(equals: _isSameKey, hashCode: _keyHashCode);

/// Counts each distinct element of [items] in a single pass, in first-seen
/// order, with every `double.nan` collapsed into one key.
///
/// A default map cannot do this: `NaN != NaN`, so each NaN becomes a key that
/// can never be looked up again, and reading `entries` then throws a
/// [TypeError] because the lookup behind each entry returns `null`.
Map<T, int> frequencyMapOf<T>(Iterable<T> items) {
  final Map<T, int> counts = nanSafeMap<T, int>();
  for (final T item in items) {
    counts.update(item, (int count) => count + 1, ifAbsent: () => 1);
  }
  return counts;
}

/// Returns the entry of [counts] whose count wins under [isBetter], or `null`
/// when [counts] is empty. Ties keep the earliest entry, so [isBetter] must be
/// a strict comparison.
MapEntry<T, int>? pickFrequencyEntry<T>(
  Map<T, int> counts,
  bool Function(int candidate, int best) isBetter,
) {
  MapEntry<T, int>? picked;
  for (final MapEntry<T, int> entry in counts.entries) {
    // The first entry seeds the result; later ones must strictly beat it.
    if (picked == null || isBetter(entry.value, picked.value)) {
      picked = entry;
    }
  }
  return picked;
}

// `==` plus the one case it gets wrong for map keys: NaN must equal NaN.
bool _isSameKey(Object? a, Object? b) => a == b || (_isNan(a) && _isNan(b));

// Must agree with _isSameKey: keys treated as equal need equal hashes.
int _keyHashCode(Object? key) => _isNan(key) ? _nanHash : key.hashCode;

// Keys are generic, so check the runtime type before asking about NaN.
bool _isNan(Object? value) => value is double && value.isNaN;
