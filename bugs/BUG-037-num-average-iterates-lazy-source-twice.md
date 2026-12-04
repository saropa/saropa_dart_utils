# BUG-037: `average` on `Iterable<num>` — iterates a lazy source twice

**File:** `lib/num/num_iterable_extensions.dart`
**Severity:** 🟡 Medium
**Category:** Logic Error
**Status:** Open

---

## Summary

`average` copies the source with `toList()` for the count, then sums `this` again. A lazy source runs twice, and a source whose values differ per iteration yields a sum and a count from different data.

---

## Attribution Evidence

```bash
grep -rn "get average" lib/num/
# lib/num/num_iterable_extensions.dart:13
```

---

## Reproduction

```dart
int n = 0;
final Iterable<int> source = <int>[1, 2].map((int v) => v + 10 * n++);
print(source.average); // iteration 1: [1, 12]; iteration 2 (summed): [21, 32]
// ACTUAL: 26.5   EXPECTED: 6.5, with the map callback run twice rather than four times
```

---

## Root Cause

```dart
final List<num> list = toList();      // first iteration
if (list.isEmpty) return null;
return sum.toDouble() / list.length;  // sum folds `this`: second iteration
```

---

## Suggested Fix

Fold `list` instead of `this`.

---

## Missing Tests

A lazy source with a call counter.
