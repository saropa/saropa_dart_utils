import 'package:meta/meta.dart';
import 'package:saropa_dart_utils/src/iterable/frequency_map_utils.dart';

/// Group by key with optional value transform.
extension IterableGroupByTransformExtensions<T> on Iterable<T> {
  /// Groups by [keyOf] and transforms values with [valueTransform].
  /// Returns Map<K, List<U>>. Every `double.nan` key lands in one group.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  Map<K, List<U>> groupByTransform<K, U>(K Function(T) keyOf, U Function(T) valueTransform) {
    // A default map made one unreachable key per NaN (NaN != NaN), so reading
    // the result's entries threw a TypeError. nanSafeMap folds NaN keys.
    final Map<K, List<U>> result = nanSafeMap<K, List<U>>();
    for (final T element in this) {
      final K key = keyOf(element);
      result.putIfAbsent(key, () => <U>[]).add(valueTransform(element));
    }
    return result;
  }
}
