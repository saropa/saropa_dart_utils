# BUG-006: `flattenHierarchy()` — nodes in a parent cycle (or self-parent) are silently dropped; dartdoc claims "unbounded recursion"

**File:** `lib/graph/hierarchy_utils.dart`
**Severity:** 🟡 Medium
**Category:** Data Loss
**Status:** Closed

<!-- Status values: Open → Investigating → Fix Ready → Closed -->

---

## Summary

Given nodes whose parent links form a cycle (`a -> b -> a`) or a self-parent (`x -> x`), `flattenHierarchy` returns the reachable tree and silently omits every node in the cycle. The dartdoc says a cycle "causes unbounded recursion", which is not what happens. Duplicate ids with different parents are also collapsed silently (last parent wins).

---

## Attribution Evidence

```bash
grep -rn "flattenHierarchy\|hierarchyFromParentIds" lib/
# lib/graph/hierarchy_utils.dart:30:List<(String, int)> flattenHierarchy(List<HierarchyUtils> nodes) {
# lib/graph/hierarchy_utils.dart:53:Map<String, String?> hierarchyFromParentIds(List<HierarchyUtils> nodes) => {
grep -n "cycle\|dup" test/graph/hierarchy_utils_test.dart
# (no output: neither case is tested)
```

---

## Reproduction

```dart
import 'package:saropa_dart_utils/graph/hierarchy_utils.dart';

void main() {
  print(flattenHierarchy(<HierarchyUtils>[
    HierarchyUtils('r'), HierarchyUtils('a', 'b'), HierarchyUtils('b', 'a'),
  ])); // ACTUAL: [(r, 0)] — a and b vanish; EXPECTED per dartdoc: unbounded recursion; sensible: throw or report them
  print(flattenHierarchy(<HierarchyUtils>[HierarchyUtils('r'), HierarchyUtils('x', 'x')])); // ACTUAL: [(r, 0)]
  print(flattenHierarchy(<HierarchyUtils>[
    HierarchyUtils('r'), HierarchyUtils('s'), HierarchyUtils('c', 'r'), HierarchyUtils('c', 's'),
  ])); // ACTUAL: [(r, 0), (s, 0), (c, 1)] — one of the two `c` entries is dropped, no signal
}
```

**Frequency:** Always for those input shapes.

---

## Expected vs Actual

| | Behavior |
|---|---|
| **Expected** | Documented, deterministic handling: throw `ArgumentError` (or return cycle members at a sentinel level) and say so in the dartdoc. |
| **Actual** | Silent omission; the dartdoc describes a failure mode that cannot occur (a cycle has no root, so `visit` is never entered for it). |

---

## Root Cause

```dart
// lib/graph/hierarchy_utils.dart ~line 30-47
final Map<String, String?> parent = {for (final n in nodes) n.id: n.parentId}; // duplicate ids collapse here
...
if (p == null || p.isEmpty || !ids.contains(p)) visit(root.id, 0); // only nodes with a missing parent seed the walk
// cycle members all have an existing parent => never seeds => never visited => dropped
// visit() also scans every map entry per node: O(n^2)
```

---

## Impact

- Corrupt parent data (a common import problem) yields a smaller tree with no error; callers cannot tell that nodes were lost.
- The misleading dartdoc sends reviewers looking for a stack overflow that never occurs.

---

## Suggested Fix

```dart
// Build a children map once (O(n)), seed from roots, then compare visited.length with
// the number of unique ids: if smaller, throw ArgumentError naming the unreachable ids
// (or expose them). Fix the dartdoc. Keep the signature (new optional named parameter at most).
```

---

## Missing Tests

```dart
group('flattenHierarchy malformed input', () {
  test('should not silently drop nodes in a parent cycle', () {
    expect(() => flattenHierarchy(<HierarchyUtils>[
      HierarchyUtils('r'), HierarchyUtils('a', 'b'), HierarchyUtils('b', 'a'),
    ]), throwsArgumentError);
  });
  test('should handle a self-parent node explicitly', () { /* assert the documented behavior */ });
  test('should handle duplicate ids with different parents explicitly', () { /* ... */ });
});
```

---

## Changes Made

`lib/graph/hierarchy_utils.dart`, signature unchanged:

- `flattenHierarchy` throws `ArgumentError`, naming the ids, for nodes unreachable from a root (parent cycle, self-parent, and their descendants).
- It throws `ArgumentError`, naming the ids, for one id listed with different parents. Null and `''` compare as equal.
- Exact duplicates behave as before: a repeated child is collapsed; a repeated root is emitted, with its subtree, once per listing.
- A child map is built once (O(n)) and walked with an explicit stack. Output order for valid input is unchanged.
- Dartdoc corrected on `flattenHierarchy` and `hierarchyFromParentIds` (behavior of the latter unchanged).

`test/graph/hierarchy_utils_test.dart`: added ordering, 100000-deep chain, cycle, self-parent, conflicting duplicate and exact duplicate tests. 21 of 21 pass.

`CHANGELOG.md`: entry under Unreleased.

---

## Commits

- `1c19dfc` Throw on cycles and conflicting ids in flattenHierarchy

---

## Environment

- saropa_dart_utils version: 2.0.0
- Dart SDK version: 3.9.4 (reproduced on an isolated copy of the file)
- Triggering input / call site: the three snippets above
