import 'package:meta/meta.dart';
import 'package:saropa_dart_utils/iterable/occurrence.dart';

/// Saropa extensions for [List]s of [bool]s
///
extension BoolIterableExtensions on Iterable<bool> {
  /// Finds the most common value in the list.
  ///
  /// Returns an [Occurrence] containing the most common value and its
  /// frequency.
  /// If the list is empty, returns null.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  Occurrence<bool>? mostOccurrences() {
    final (int trueCount, int falseCount) = _tally();
    // Both zero means the iterable was empty.
    if (trueCount + falseCount == 0) {
      return null;
    }

    // When counts are equal, true is returned (consistent behavior)
    if (trueCount >= falseCount) {
      return Occurrence<bool>(true, trueCount);
    }

    return Occurrence<bool>(false, falseCount);
  }

  /// Finds the least common value in the list.
  ///
  /// Returns an [Occurrence] containing the least common value and its
  /// frequency.
  /// If the list is empty, returns null.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  Occurrence<bool>? leastOccurrences() {
    final (int trueCount, int falseCount) = _tally();
    // Both zero means the iterable was empty.
    if (trueCount + falseCount == 0) {
      return null;
    }

    // When counts are equal, false is returned (consistent behavior)
    if (falseCount <= trueCount) {
      return Occurrence<bool>(false, falseCount);
    }

    return Occurrence<bool>(true, trueCount);
  }

  // Counts both values in ONE pass. Using countTrue and then length iterated a
  // lazy source repeatedly, so the two counts could come from different data.
  (int, int) _tally() {
    int trueCount = 0;
    int falseCount = 0;
    for (final bool value in this) {
      // Every element lands in exactly one of the two counters.
      if (value) {
        trueCount++;
      } else {
        falseCount++;
      }
    }
    return (trueCount, falseCount);
  }

  /// Checks if any element in the iterable is `true`.
  ///
  /// This getter iterates through each element in the iterable. If it
  /// encounters an element that is `true`, it returns `true`. If no such
  /// element is found after iterating through all elements, it returns
  /// `false`.
  ///
  /// Returns:
  /// - `true` if at least one element in the iterable is `true`.
  /// - `false` if no elements in the iterable are `true` or the iterable
  ///  is empty.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get anyTrue => any((bool e) => e);

  /// Checks if any element in the iterable is `false`.
  ///
  /// This getter iterates through each element in the iterable. If it
  /// encounters an element that is `false`, it returns `true`. If no such
  /// element is found after iterating through all elements, it returns
  /// `false`.
  ///
  /// Returns:
  /// - `true` if at least one element in the iterable is `false`.
  /// - `false` if no elements in the iterable are `false` or the iterable is
  ///  empty.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get anyFalse => any((bool e) => !e);

  /// Counts the number of `true` values in the iterable.
  ///
  /// This getter iterates through each element in the iterable and increments
  /// a counter each time it encounters a `true` value. The final count is
  /// returned.
  ///
  /// Returns:
  /// - The number of `true` values in the iterable.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  int get countTrue => where((bool e) => e).length;

  /// Counts the number of `false` values in the iterable.
  ///
  /// This getter iterates through each element in the iterable and increments
  /// a counter each time it encounters a `false` value. The final count is
  /// returned.
  ///
  /// Returns:
  /// - The number of `false` values in the iterable.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  int get countFalse => where((bool e) => !e).length;

  /// Reverses the boolean values in the list.
  ///
  /// This method iterates through each element in the list and flips its
  /// value. If the element is `true`, it becomes `false`, and vice versa.
  /// A new list with the reversed values is returned.
  ///
  /// Returns:
  /// - A new list with the boolean values reversed.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  List<bool> get reverse => map((bool b) => !b).toList();
}
