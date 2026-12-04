import 'package:meta/meta.dart';
import 'package:saropa_dart_utils/iterable/occurrence.dart';
import 'package:saropa_dart_utils/src/iterable/frequency_map_utils.dart';

/// NOTE: Dart's type system doesn't consider int to be a subtype of
///       Comparable&lt;int&gt;, even though int does implement
///       Comparable&lt;num&gt;
///
extension IntIterableExtensions on Iterable<int> {
  /// Returns an [Occurrence] of the most common value and its frequency,
  /// or `null` if the iterable is empty.
  ///
  /// The iterable is read once, so a lazy source (`map`, `where`, a
  /// generator) runs its callbacks once. Ties go to the value seen first.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  Occurrence<int>? mostOccurrences() {
    // The old code called isEmpty and then looped, running a lazy source
    // twice. The shared counter reads it once, in first-seen order, so ties
    // are deterministic instead of following HashMap order.
    final MapEntry<int, int>? mostCommonEntry = pickFrequencyEntry(
      frequencyMapOf<int>(this),
      // Strict comparison: on a tie the first-seen value wins.
      (int candidate, int best) => candidate > best,
    );
    // No entry means the iterable was empty.
    if (mostCommonEntry == null) {
      return null;
    }

    return Occurrence<int>(mostCommonEntry.key, mostCommonEntry.value);
  }

  /// Returns an [Occurrence] of the least common value and its frequency,
  /// or `null` if the iterable is empty.
  ///
  /// The iterable is read once, so a lazy source (`map`, `where`, a
  /// generator) runs its callbacks once. Ties go to the value seen first.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  Occurrence<int>? leastOccurrences() {
    // Single pass for the same reason as mostOccurrences (isEmpty plus a loop
    // ran a lazy source twice); first-seen order makes ties deterministic.
    final MapEntry<int, int>? leastCommonEntry = pickFrequencyEntry(
      frequencyMapOf<int>(this),
      // Strict comparison: on a tie the first-seen value wins.
      (int candidate, int best) => candidate < best,
    );
    // No entry means the iterable was empty.
    if (leastCommonEntry == null) {
      return null;
    }

    return Occurrence<int>(leastCommonEntry.key, leastCommonEntry.value);
  }
}
