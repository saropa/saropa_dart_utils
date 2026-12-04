# BUG-004: `mostOccurrences()` / `leastOccurrences()` — throws `TypeError` when the iterable contains `NaN`

**File:** `lib/double/double_iterable_extensions.dart` (also `lib/iterable/iterable_extensions.dart`)
**Severity:** 🟡 Medium
**Category:** Edge Case
**Status:** Closed

<!-- Status values: Open → Investigating → Fix Ready → Closed -->

---

## Summary

Any `Iterable<double>` (or `Iterable<Object>` holding doubles) that contains `double.nan` makes `mostOccurrences()` / `leastOccurrences()` throw `_TypeError: type 'Null' is not a subtype of type 'int' in type cast` instead of returning an `Occurrence`. It should either count `NaN` as one bucket or skip it, and document which.

---

## Attribution Evidence

```bash
grep -rn "mostOccurrences\|leastOccurrences" lib/
# lib/double/double_iterable_extensions.dart:46:  Occurrence<double>? mostOccurrences() {
# lib/double/double_iterable_extensions.dart:82:  Occurrence<double>? leastOccurrences() {
# lib/iterable/iterable_extensions.dart:26:  Occurrence<T>? mostOccurrences() {
# lib/iterable/iterable_extensions.dart:62:  Occurrence<T>? leastOccurrences() {
grep -n "HashMap<double, int>\|frequencyMap.update" lib/double/double_iterable_extensions.dart
# lib/double/double_iterable_extensions.dart:52:    final HashMap<double, int> frequencyMap = HashMap<double, int>();
# lib/double/double_iterable_extensions.dart:59:      frequencyMap.update(item, (int value) => value + 1, ifAbsent: () => 1);
```

Found by `saropa_scan dupes` (clusters clone-001/-002/-008/-009: four near-identical frequency-map bodies); reading the clones exposed the shared flaw.

---

## Reproduction

```dart
import 'package:saropa_dart_utils/double/double_iterable_extensions.dart';

void main() {
  final double n = double.nan;
  print(<double>[n, 1.0, 1.0].leastOccurrences()); // ACTUAL: throws _TypeError (type 'Null' is not a subtype of type 'int')
  print(<double>[n].mostOccurrences());            // ACTUAL: throws — EXPECTED: Occurrence(NaN, 1) or the NaN skipped
  print(<double>[n, n, n, 1.0].mostOccurrences()); // ACTUAL: throws — EXPECTED: Occurrence(NaN, 3) (or Occurrence(1.0, 1) if NaN skipped)
}
```

**Frequency:** Always, whenever at least one `NaN` is present (verified on Dart 3.9.4 VM).

---

## Expected vs Actual

| | Behavior |
|---|---|
| **Expected** | A defined result: NaN counted as one value (it is a legitimate `double`), or NaN ignored; documented either way. Never an exception from a `@useResult` query on valid input. |
| **Actual** | `TypeError` thrown from `MapBase.entries` while folding. |

---

## Root Cause

`NaN != NaN`, so a `HashMap<double, int>` stores each NaN under a key that can never be looked up again. `frequencyMap.entries` builds each entry with `this[key] as int`; the lookup returns `null` for the NaN key and the cast throws.

```dart
// lib/double/double_iterable_extensions.dart ~line 52-66
final HashMap<double, int> frequencyMap = HashMap<double, int>();
for (final double item in this) {
  frequencyMap.update(item, (int value) => value + 1, ifAbsent: () => 1); // NaN: always ifAbsent, never found again
}
final MapEntry<double, int>? mostCommonEntry = frequencyMap.entries.fold(...); // entries -> this[NaN] == null -> cast fails
```

The same body is copy-pasted into `leastOccurrences` (~line 82-110) and the generic versions in `lib/iterable/iterable_extensions.dart` (~lines 26 and 62), which fail identically for an `Iterable<Object>` of NaNs.

---

## Impact

- Statistics code over sensor/CSV data routinely contains NaN; a thrown cast error from a "find the mode" helper is surprising and hard to trace.
- Throwing a `TypeError` (not an `ArgumentError`/documented state error) means callers cannot reasonably catch it.

---

## Suggested Fix

```dart
// Count in a LinkedHashMap keyed by a canonical key so NaN collapses to one bucket,
// e.g. key = item.isNaN ? _nanKey : item (a private sentinel such as double.nan
// replaced by a const Object), or filter NaN first and document it.
// Do the counting in ONE private helper shared by int/double/generic/enum
// variants (see plans/scanner/SELF_SCAN.md, cluster C1) so the fix lands once.
```

Do not change public signatures.

---

## Missing Tests

```dart
group('mostOccurrences / leastOccurrences NaN handling', () {
  test('should not throw when the list contains NaN', () {
    expect(() => <double>[double.nan, 1.0, 1.0].mostOccurrences(), returnsNormally);
    expect(() => <double>[double.nan, 1.0, 1.0].leastOccurrences(), returnsNormally);
  });
  test('should treat NaN as a single value (or skip it) consistently', () {
    expect(<double>[double.nan, double.nan, 1.0].mostOccurrences()?.count, equals(2));
  });
});
```

---

## Changes Made

- New internal `lib/src/iterable/frequency_map_utils.dart`: `frequencyMapOf` counts in one pass in a `LinkedHashMap` whose equality folds every NaN into one key; `pickFrequencyEntry` keeps the first-seen entry on a tie; `nanSafeMap` gives the same key handling to other maps.
- `mostOccurrences` / `leastOccurrences` (double, int, generic), `List.topOccurrence` and `countBy` use it; `groupBy` and `groupByTransform` use `nanSafeMap`.
- Behavior change: ties go to the first-seen value (was `HashMap` order).
- Tests: `test/double/double_iterable_extensions_test.dart`, `test/int/int_iterable_extensions_test.dart`, `test/iterable/iterable_extensions_test.dart`, `test/iterable/iterable_more_extensions_test.dart`, `test/iterable/iterable_group_by_extensions_test.dart`, `test/list/list_extensions_test.dart`.

---

## Commits

- `6975d5b` (fix, tests, CHANGELOG)

---

## Environment

- saropa_dart_utils version: 2.0.0
- Dart SDK version: 3.9.4 (VM, reproduced on isolated copies of the two lib files; repo requires >=3.13)
- Triggering input / call site: `<double>[double.nan, 1.0, 1.0].leastOccurrences()`
