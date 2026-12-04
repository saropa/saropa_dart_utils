import 'package:meta/meta.dart';
import 'package:saropa_dart_utils/iterable/occurrence.dart';
import 'package:saropa_dart_utils/src/iterable/frequency_map_utils.dart';

/// Extension on Iterable&lt;double&gt; to provide additional properties and
///  methods specifically for lists of doubles.
extension DoubleIterableExtensions on Iterable<double> {
  /// Finds the smallest occurrence in the list.
  ///
  /// Returns the smallest element in the list based on the Comparable
  /// implementation.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  double? smallestOccurrence() {
    // check if the list is empty before calling reduce
    if (isEmpty) {
      return null;
    }

    return reduce((double value, double element) => value.compareTo(element) < 0 ? value : element);
  }

  /// Finds the biggest occurrence in the list.
  ///
  /// Returns the biggest element in the list based on the Comparable
  /// implementation.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  double? biggestOccurrence() {
    // check if the list is empty before calling reduce
    if (isEmpty) {
      return null;
    }

    return reduce((double value, double element) => value.compareTo(element) > 0 ? value : element);
  }

  /// Finds the most common value in the list.
  ///
  /// Returns an [Occurrence] containing the most common value and its
  /// frequency.
  /// If the list is empty, returns null.
  ///
  /// All `double.nan` values count as one value; ties go to the value seen
  /// first.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  Occurrence<double>? mostOccurrences() {
    // The shared counter folds every NaN into one key (a default map throws
    // on NaN) and reads this iterable once, so lazy sources run only once.
    final MapEntry<double, int>? mostCommonEntry = pickFrequencyEntry(
      frequencyMapOf<double>(this),
      // Strict comparison: on a tie the first-seen value wins.
      (int candidate, int best) => candidate > best,
    );
    // No entry means the iterable was empty.
    if (mostCommonEntry == null) {
      return null;
    }

    return Occurrence<double>(mostCommonEntry.key, mostCommonEntry.value);
  }

  /// Finds the least common value in the list.
  ///
  /// Returns an [Occurrence] containing the least common value and its
  /// frequency.
  /// If the list is empty, returns null.
  ///
  /// All `double.nan` values count as one value; ties go to the value seen
  /// first.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  Occurrence<double>? leastOccurrences() {
    // The shared counter folds every NaN into one key (a default map throws
    // on NaN) and reads this iterable once, so lazy sources run only once.
    final MapEntry<double, int>? leastCommonEntry = pickFrequencyEntry(
      frequencyMapOf<double>(this),
      // Strict comparison: on a tie the first-seen value wins.
      (int candidate, int best) => candidate < best,
    );
    // No entry means the iterable was empty.
    if (leastCommonEntry == null) {
      return null;
    }

    return Occurrence<double>(leastCommonEntry.key, leastCommonEntry.value);
  }
}
