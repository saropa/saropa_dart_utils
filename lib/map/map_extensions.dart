import 'dart:math';

import 'package:meta/meta.dart';

/// Closing bracket with trailing comma for list display in
/// [StringMapExtensions.formatMap].
const String _listClosingBracket = '],\n';

/// Writes a formatted representation of [value] to [buffer].
/// Audited: 2026-06-12 11:26 EDT
void _writeFormattedValue({
  required StringBuffer buffer,
  required Object? value,
  required String indent,
}) {
  final String doubleIndent = '$indent$indent';
  // Render by shape: nested maps recurse for indented sub-formatting; lists are
  // expanded one element per line inside brackets; anything else is written as
  // its toString. This is debug/pretty output, not a strict serialization.
  switch (value) {
    case final Map<String, dynamic> nestedMap:
      // Recurse so nested maps keep the indented multi-line format.
      buffer.write(nestedMap.formatMap());
      buffer.write('\n');
    case final List<dynamic> list:
      // One item per line, indented a level deeper than the key.
      buffer.write('[\n');
      for (final dynamic listItem in list) {
        buffer
          ..write(doubleIndent)
          ..write(listItem)
          ..write(',\n');
      }
      buffer.write(indent);
      buffer.write(_listClosingBracket);
    default:
      // Scalars (and anything else): write the value directly.
      buffer.write(value);
      buffer.write(',\n');
  }
}

/// Extension methods for generic maps.
extension MapExt<K, V> on Map<K, V> {
  /// Returns this map, or `null` if it is empty.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  Map<K, V>? nullIfEmpty() => isEmpty ? null : this;

  /// Returns up to [count] random entries from this map, excluding any keys
  /// present in [ignoreList].
  ///
  /// Returns `null` if no eligible entries remain after exclusion. Pass a seeded
  /// [random] for deterministic, testable output; it defaults to a fresh
  /// [Random] (matching the injectable-RNG convention used elsewhere in the
  /// library so this method is reproducible in tests).
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  List<MapEntry<K, V>>? getRandomListExcept({
    required int count,
    required List<K>? ignoreList,
    Random? random,
  }) {
    final Set<K> ignore = ignoreList?.toSet() ?? <K>{};
    final List<MapEntry<K, V>> available = entries
        .where((MapEntry<K, V> e) => !ignore.contains(e.key))
        .toList();
    if (available.isEmpty) {
      return null;
    }

    available.shuffle(random ?? Random());

    // Clamp count: `take` throws a RangeError on a negative argument, and a
    // count above the available size simply takes them all.
    return available.take(count < 0 ? 0 : count).toList();
  }
}

/// Extension methods for String-keyed dynamic maps.
extension StringMapExtensions on Map<String, dynamic> {
  /// Returns a human-readable string representation of this map with
  /// indentation.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  String formatMap() {
    if (isEmpty) {
      return '';
    }

    const String indent = '  ';
    final StringBuffer buffer = StringBuffer('{\n');
    for (final MapEntry<String, dynamic> entry in entries) {
      buffer
        ..write(indent)
        ..write(entry.key)
        ..write(': ');
      _writeFormattedValue(
        buffer: buffer,
        value: entry.value,
        indent: indent,
      );
    }
    buffer.write('}');

    return buffer.toString();
  }

  /// Returns the value for [childKey] as a `String`, or `null` if the key is
  /// missing or the value is not a `String`.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  String? getChildString(String childKey) {
    final dynamic value = this[childKey];

    return value is String ? value : null;
  }

  /// Returns the nested value at [childKey] → [grandChildKey], or `null` if
  /// either key is missing or the child is not a map.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  dynamic getGrandchild(String childKey, String grandChildKey) {
    final dynamic child = this[childKey];
    if (child is Map<dynamic, dynamic>) {
      return child[grandChildKey];
    }

    return null;
  }

  /// Returns the nested value at [childKey] → [grandChildKey] as a `String`,
  /// or `null` if either key is missing or the value is not a `String`.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  String? getGrandchildString(String childKey, String grandChildKey) {
    final dynamic value = getGrandchild(childKey, grandChildKey);

    return value is String ? value : null;
  }

  /// Returns the nested value at [childKey] → [grandChildKey] →
  /// [greatGrandChildKey], or `null` if any key is missing.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  dynamic getGreatGrandchild({
    required String childKey,
    required String grandChildKey,
    required String greatGrandChildKey,
  }) {
    final dynamic grandChild = getGrandchild(childKey, grandChildKey);
    if (grandChild is Map<dynamic, dynamic>) {
      return grandChild[greatGrandChildKey];
    }

    return null;
  }

  /// Returns the nested value at [childKey] → [grandChildKey] →
  /// [greatGrandChildKey] as a `String`, or `null` if any key is missing or
  /// the value is not a `String`.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  String? getGreatGrandchildString({
    required String childKey,
    required String grandChildKey,
    required String greatGrandChildKey,
  }) {
    final dynamic value = getGreatGrandchild(
      childKey: childKey,
      grandChildKey: grandChildKey,
      greatGrandChildKey: greatGrandChildKey,
    );

    return value is String ? value : null;
  }

  /// Returns the value for [key] as a `Map<String, dynamic>`, or `null` if the
  /// key is missing or the value cannot be converted.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  Map<String, dynamic>? getValue(String? key) {
    if (isEmpty || key == null) {
      return null;
    }

    final dynamic value = this[key];

    return MapExtensions.toMapStringDynamic(value);
  }

  /// Returns `true` after removing all keys in [removeKeysList] from this map.
  ///
  /// When [recurseChildValues] is `true` (default), keys are also removed from
  /// nested `Map<String, dynamic>` values. Recursion follows the map's nesting
  /// depth, so disable [recurseChildValues] for untrusted, arbitrarily-deep input.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool removeKeys(List<String>? removeKeysList, {bool recurseChildValues = true}) {
    if (removeKeysList == null || removeKeysList.isEmpty) {
      return false;
    }

    removeWhere((String key, _) => removeKeysList.contains(key));
    if (recurseChildValues) {
      // ignore: saropa_lints/avoid_uncaught_future_errors -- updateAll is synchronous; no future to handle
      updateAll(
        (String _, dynamic value) {
          // ignore: unused_result, saropa_lints/avoid_ignoring_return_values -- recursive in-place mutation; bool result intentionally discarded
          if (value is Map<String, dynamic>) value.removeKeys(removeKeysList);

          return value;
        },
      );
    }

    return true;
  }

  /// Returns a new `Map<String, dynamic>` with keys sorted alphabetically.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  Map<String, dynamic> toKeySorted() => Map<String, dynamic>.fromEntries(
    entries.toList()..sort(
      (MapEntry<String, dynamic> a, MapEntry<String, dynamic> b) => a.key.compareTo(b.key),
    ),
  );
}

/// Utility class for map operations.
abstract final class MapExtensions {
  /// Total number of elements across every iterable value in [inputMap].
  ///
  /// Folds the `.length` of each value into a single running `int`, so the
  /// result is the combined element count of all the iterables, ignoring the
  /// keys entirely. Generic over key type `K` and element type `V`, so it
  /// works on any `Map<K, List<V>>`, `Map<K, Set<V>>`, or
  /// `Map<K, Iterable<V>>`. Typical use is sizing grouped collections such as
  /// `Map<Section, List<Item>>` (e.g. counting selected items across grouped
  /// sections).
  ///
  /// Edge cases:
  /// - Empty map or all-empty values: returns `0`.
  /// - `Set` values: counts the post-deduplication `.length`, not the number
  ///   of values that were inserted (`{1, 1}` contributes `1`, not `2`).
  /// - Lazy iterables (from `Iterable.generate`, `map(...)`, `where(...)`):
  ///   `.length` materializes the iterable, so the count is correct.
  /// - Element CONTENT is irrelevant — only `.length` is read. A multi-code-
  ///   unit emoji, a combining-mark string, and `null` each count as exactly
  ///   one element.
  /// - Order-independent: rearranging keys or empty/non-empty values does not
  ///   change the result, because addition is commutative.
  /// - Non-mutating: neither [inputMap] nor any of its iterable values is
  ///   altered; `fold` only reads `.length`.
  ///
  /// Example:
  /// ```dart
  /// MapExtensions.countItems(<String, List<int>>{
  ///   'a': <int>[1, 2],
  ///   'b': <int>[3],
  ///   'c': <int>[],
  /// }); // 3
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  static int countItems<K, V>(Map<K, Iterable<V>> inputMap) =>
      inputMap.values.fold<int>(0, (int sum, Iterable<V> iter) => sum + iter.length);

  /// Toggles [value] in the list at [key] within [map].
  ///
  /// If [add] is `null`, toggles based on current presence.
  /// If [add] is `true`, adds the value. If `false`, removes it.
  /// Audited: 2026-06-12 11:26 EDT
  static void mapToggleValue<K, V>({
    required Map<K, List<V>> map,
    required K key,
    required V value,
    bool? add,
  }) {
    if (value == null) return;
    final bool shouldAdd = add ?? !mapContainsValue(map: map, key: key, value: value);
    if (shouldAdd) {
      mapAddValue(map: map, key: key, value: value);
    } else {
      mapRemoveValue(map: map, key: key, value: value);
    }
  }

  /// Adds [value] to the list at [key] within [map], creating the list if
  /// absent.
  ///
  /// Uses an immutable approach: creates a new list rather than mutating the
  /// existing one.
  ///
  /// Example:
  /// ```dart
  /// final map = <String, List<int>>{};
  /// MapExtensions.mapAddValue(map: map, key: 'scores', value: 100); // {'scores': [100]}
  /// MapExtensions.mapAddValue(map: map, key: 'scores', value: 200); // {'scores': [100, 200]}
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  static void mapAddValue<K, V>({required Map<K, List<V>> map, required K key, required V value}) {
    if (value == null) return;
    // ignore: saropa_lints/avoid_parameter_mutation -- function is designed to mutate the map parameter
    map.update(key, (List<V> list) => [...list, value], ifAbsent: () => <V>[value]);
  }

  /// Removes all occurrences of [value] from the list at [key] within [map].
  ///
  /// Uses an immutable approach: creates a new filtered list rather than
  /// mutating the existing one.
  ///
  /// Example:
  /// ```dart
  /// final map = <String, List<int>>{'scores': [100, 200, 100]};
  /// MapExtensions.mapRemoveValue(map: map, key: 'scores', value: 100); // {'scores': [200]}
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  static void mapRemoveValue<K, V>({
    required Map<K, List<V>> map,
    required K key,
    required V value,
  }) {
    if (value == null) return;
    // ignore: saropa_lints/avoid_parameter_mutation -- function is designed to mutate the map parameter
    map.update(
      key,
      (List<V> list) => list.where((V v) => v != value).toList(),
      ifAbsent: () => <V>[],
    );
  }

  /// Returns `true` if the list at [key] within [map] contains [value].
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  static bool mapContainsValue<K, V>({
    required Map<K, List<V>> map,
    required K key,
    required V value,
  }) {
    if (value == null) {
      return false;
    }

    return map[key]?.contains(value) ?? false;
  }

  /// Returns [json] as a `Map<String, dynamic>`, or `null` if conversion is
  /// not possible.
  ///
  /// All keys are converted to `String` via `toString()`. Two distinct source
  /// keys can collapse to the same string (e.g. the `int` `1` and the `String`
  /// `'1'` both become `'1'`); without handling, one value is silently lost.
  /// The collision policy is explicit:
  /// - [throwOnDuplicate] `true`: throws [ArgumentError] on the first collision
  ///   so callers can detect lossy input instead of dropping data silently.
  /// - [ensureUniqueKey] `true`: keeps the **first** colliding value.
  /// - both `false` (default): the **last** colliding value wins (matches
  ///   Dart's `Map.map` overwrite behavior).
  ///
  /// [throwOnDuplicate] takes precedence over [ensureUniqueKey].
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  static Map<String, dynamic>? toMapStringDynamic(
    dynamic json, {
    bool ensureUniqueKey = false,
    bool throwOnDuplicate = false,
  }) {
    if (json == null) {
      return null;
    }

    if (json is Map<String, dynamic>) {
      return json;
    }

    if (json is Map<dynamic, dynamic>) {
      final Map<String, dynamic> result = <String, dynamic>{};
      for (final MapEntry<dynamic, dynamic> entry in json.entries) {
        final String key = entry.key.toString();
        // Detect string-key collisions before overwriting so any data loss is a
        // deliberate, caller-chosen outcome rather than a silent surprise.
        if (result.containsKey(key)) {
          if (throwOnDuplicate) {
            throw ArgumentError(
              'Duplicate key after toString() conversion: "$key" '
              '(from ${entry.key.runtimeType})',
            );
          }
          // Keep the first occurrence; skip this colliding value.
          if (ensureUniqueKey) {
            continue;
          }
          // Otherwise fall through and let the last value win.
        }
        result[key] = entry.value;
      }

      return result;
    }

    return null;
  }
}
