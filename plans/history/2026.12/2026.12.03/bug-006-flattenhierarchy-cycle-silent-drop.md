# BUG-006: `flattenHierarchy()` — nodes in a parent cycle (or self-parent) are silently dropped; dartdoc claims "unbounded recursion"

**File:** `lib/graph/hierarchy_utils.dart`
**Severity:** 🟡 Medium
**Category:** Data Loss
**Status:** Fixed

<!-- Status values: Open → Investigating → Fix Ready → Fixed -->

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
- Exact duplicates are collapsed, root or child (see Follow-up hardening).
- A child map is built once (O(n)) and walked with an explicit stack. Output order for valid input without repeated roots is unchanged.
- Dartdoc corrected on `flattenHierarchy` and `hierarchyFromParentIds` (behavior of the latter unchanged).

Tests: added ordering, 100000-deep chain, cycle, self-parent, conflicting duplicate and exact duplicate cases, in `test/graph/hierarchy_utils_flatten_test.dart`. 21 of 21 pass across that file and `test/graph/hierarchy_utils_test.dart`.

`CHANGELOG.md`: entry under Unreleased.

---

## Commits

- `1c19dfc` Throw on cycles and conflicting ids in flattenHierarchy

---

## Environment

- saropa_dart_utils version: 2.0.0
- Dart SDK version: 3.9.4 (reproduced on an isolated copy of the file)
- Triggering input / call site: the three snippets above

---

## Finish Report (2026-12-03)

### Defect

`flattenHierarchy` in `lib/graph/hierarchy_utils.dart` omitted every node in a parent cycle, every self-parent node and every descendant of either, without any signal. One id listed with different parents was collapsed to the last parent listed. The dartdoc described a cycle as causing unbounded recursion, which could not occur because a cycle had no root from which to start the walk.

### Change

- Input is validated before the walk, with null and `''` normalized to the same "no parent" value (see Follow-up hardening).
- A parent-to-children map is built once and walked depth-first pre-order with an explicit stack. This replaces the recursive walk that rescanned every entry for each node (O(n^2)) with an O(n) walk whose depth is not limited by the call stack.
- Ids whose parent chain never reaches a root are detected and reported.
- The dartdoc of `flattenHierarchy` and `hierarchyFromParentIds` was corrected. Both signatures are unchanged, and `hierarchyFromParentIds` behaves as before.
- `CHANGELOG.md` has an entry under Unreleased.
- The ordering and malformed-input tests are in `test/graph/hierarchy_utils_flatten_test.dart`, which keeps both hierarchy test files under the 200-line limit.
- The BUG-006 entry in `plans/scanner/SELF_SCAN.md` is marked fixed.

### Behavior

- `ArgumentError`, naming the ids, is thrown for one id listed with different parents.
- `ArgumentError`, naming the ids, is thrown for nodes unreachable from a root: parent cycle, self-parent, and their descendants.
- A node whose parent id is null, empty or absent from the input is a root.
- Output order for valid input without repeated roots is unchanged.
- Exact duplicates are collapsed, root or child (see Follow-up hardening).
- No other caller of `flattenHierarchy` exists in `lib/`; the library entry point only re-exports the file. Code outside the package that passes malformed input now receives the error.

### Verification (superseded)

Superseded by the verification under the follow-up parts below; these results describe the first fix only.

- `flutter test --no-pub test/graph/hierarchy_utils_test.dart test/graph/hierarchy_utils_flatten_test.dart`: 21 passed, 0 failed.
- `dart format` on the source file and both test files: 3 files, 0 changed.
- Analyzer and `saropa_lints` scan on the source file and both test files: not run, because free physical RAM was below the 4 GB threshold (3.91, 0.65 and 0.98 GB at three checks). Result unverified.
- Full test suite: not run.

### Outstanding

`CAPABILITIES.md` still carries the old `hierarchyFromParentIds` description ("roots have null"). The file is generated by the release script.

### Follow-up hardening

- A root listed more than once is emitted once, with its subtree once, in first-seen order. The earlier test that pinned one emission per listing was replaced.
- The dartdoc of `flattenHierarchy` states the id matching rules: exact string comparison with case and whitespace significant; a null or `''` parent means root; an unknown parent id means root.
- `validateHierarchy` and the immutable `HierarchyValidation` result (`isValid`, `conflictingIds`, `cycleIds`, `selfParentIds`, `cycleDescendantIds`) were added in the library `lib/graph/hierarchy_validation_utils.dart`, which `hierarchy_utils.dart` re-exports and the package entry point exports. Lists are ordered by first appearance of each id. For a conflicting id, the first listed parent decides reachability.
- `flattenHierarchy` detects problems by calling `validateHierarchy`, and both normalize parents through the package-internal `lib/src/graph/hierarchy_parent.dart`, which reads the public `parentId` getter. `HierarchyUtils` gains no member, so subclasses that override `parentId` and classes that implement it keep working. `flattenHierarchy` still throws `ArgumentError`, conflicts first; conflicting ids are now named in order of first appearance.
- The existing graph utilities detect cycles only over index-based adjacency lists and do not return ids, so none was reused.
- Detection follows each parent chain once without recursion, and every step is linear. Tests cover 100000 children under one repeated root with every child listed twice, and a 100000-node cycle with a 100000-node tail.
- `CHANGELOG.md` was updated, as was the local `CODE_INDEX.md`, which is excluded from version control.

Verification:

- `flutter test --no-pub` on `test/graph/hierarchy_utils_test.dart`, `test/graph/hierarchy_utils_flatten_test.dart` and `test/graph/hierarchy_utils_validation_test.dart`: 33 passed, 0 failed.
- `dart format` applied to the same six files.
- `dart analyze` on the two hierarchy source files, the package entry point and the three test files: no issues found.
- `dart run saropa_lints scan` on the same six files: 0 diagnostics, after removing a null assertion and changing one comment to a doc comment in the validation library.
- Full test suite: not run.
- `CAPABILITIES.md` is generated by the release script and does not yet list the new API.

### Follow-up repair helper

- `repairHierarchy` was added in the library `lib/graph/hierarchy_repair_utils.dart`, re-exported by `hierarchy_utils.dart` and exported by the package entry point. It returns a new list and leaves the input unmodified.
- The result holds one node per id in first-appearance order. Conflicting ids keep the first listed parent, cycle members and self-parents become roots, and descendants keep their parent links. A node that needs no change is returned as the original object; a node whose parent is removed is replaced by a plain `HierarchyUtils`. It uses the `validateHierarchy` result and runs in linear time.
- The dartdoc of `validateHierarchy` states that, for conflicting ids, the first listed parent decides reachability, so results depend on input order. A test covers both orders.
- The large-input tests carry a two-minute test `Timeout`.
- `CHANGELOG.md` records the new throw as a behavior change and lists the new API under Unreleased. The `pubspec.yaml` version was not changed. A row was added to the local `CODE_INDEX.md`.

Generator import paths, checked with all output outside the repository:

- `tool/gen_capabilities.dart`, run in a copy of `lib/` and `pubspec.yaml`, lists `validateHierarchy` and `HierarchyValidation` under `package:saropa_dart_utils/graph/hierarchy_validation_utils.dart`, and `repairHierarchy` under `package:saropa_dart_utils/graph/hierarchy_repair_utils.dart`.
- `generateCatalog` from `tool/scanner/lib/src/catalog/catalog.dart`, run on the same copy, derives the same paths for the two functions, and `isAllowedFixImportUri` accepts them. It has no `HierarchyValidation` entry, because it lists only extension members and top-level functions.
- A program importing those paths compiled and ran. `CAPABILITIES.md` and `tool/scanner/assets/catalog/generated.json` in the repository were unchanged (checksums matched).

Verification:

- `flutter test --no-pub` on the four hierarchy test files: 46 passed, 0 failed.
- `flutter test --no-pub test/tool/gen_capabilities_test.dart`: 11 passed, 0 failed.
- `dart format` applied to the hierarchy source files including `lib/src/graph/hierarchy_parent.dart`, the package entry point, `tool/gen_capabilities.dart` and the four test files.
- `dart analyze` on the same ten files: no issues found.
- `dart run saropa_lints scan` on the same ten files: 0 diagnostics.
- Full test suite: not run.
- Review corrections: the instance getter `normalizedParentId` was removed, `repairHierarchy` returns original objects where nothing changes, tests cover an overriding subclass and an implementing class, `tool/gen_capabilities.dart` skips `lib/src`, and the Unreleased headings in `CHANGELOG.md` were merged. Both catalog generators were run again outside the repository after these corrections: the public import paths are unchanged and neither lists the internal helper.

### Follow-up single-link repair and full verification

- `repairHierarchy` takes the optional named parameter `cycleBreak` of the new enum `HierarchyCycleBreak`. The default, `everyMember`, keeps the behavior described above. `singleLink` removes one link per cycle: the member appearing first in the input becomes a root and the others keep their parents. Self-parents become roots, conflicting ids keep the first listed parent, unchanged nodes remain the original objects, and the run time is linear. Tests are in `test/graph/hierarchy_utils_repair_single_link_test.dart`.
- The dartdoc continues to state that a node whose parent is removed is replaced by a plain `HierarchyUtils` without any subclass data.
- The unexported-files report in `scripts/modules/audit.py` listed `lib/src/graph/hierarchy_parent.dart`. The report now skips `lib/src`; other files are reported as before. Tests are in `scripts/tests/test_audit_exports.py`.
- The Unreleased hierarchy entries in `CHANGELOG.md` and the `CODE_INDEX.md` rows cover the new option.

Verification:

- `flutter test --no-pub`, full suite: 8458 passed, 4 failed. None of the 4 failures is in a hierarchy, `gen_capabilities` or audit test.
- `python -m unittest scripts/tests/test_audit_exports.py`: 2 passed.
- The read-only quality section of the audit, run alone, no longer lists any `lib/src` file.
- `dart format` on the eleven touched Dart files: 0 changed.
- `dart analyze` on the same eleven files: no issues found.
- `dart run saropa_lints scan` on the same eleven files: 0 diagnostics.
- Not run: the full audit script, the other Python script tests, and regeneration of the in-repository `CAPABILITIES.md` and scanner catalog.

### Follow-up index and test layout corrections

- The scanner util index (`tool/scanner/lib/src/libmatch/util_index_builder.dart`) no longer indexes members under `lib/src`, so no match can suggest a `package:saropa_dart_utils/src/` import. Those files are still parsed, so imports through them resolve. A test is in `tool/scanner/test/libmatch/libmatch_test.dart`.
- The first-listed-parent map is built in one place, `HierarchyParent.firstListed` in `lib/src/graph/hierarchy_parent.dart`, used by flattening, validation and repair. `_firstOfEachCycle` is within the 20-line limit.
- The two repair test files were merged into `test/graph/hierarchy_repair_utils_test.dart`, keeping every test. The validation tests are now `test/graph/hierarchy_validation_utils_test.dart`, and `test/src/graph/hierarchy_parent_test.dart` was added. Earlier parts of this report name the previous test files.
- `tool/gen_capabilities.dart` selects its input through `catalogFiles`, and `test/tool/gen_capabilities_test.dart` covers the `lib/src` filter.
- `test_selection.py` maps each hierarchy source file to its mirrored test. `test/graph/hierarchy_utils_flatten_test.dart` has no mirrored source name, so a change to `hierarchy_utils.dart` alone selects only `hierarchy_utils_test.dart`.

Verification:

- `flutter test --no-pub` on the four `test/graph` hierarchy files, `test/src/graph/hierarchy_parent_test.dart` and `test/tool/gen_capabilities_test.dart`: 69 passed, 0 failed.
- `dart test` in `tool/scanner` on `test/libmatch/libmatch_test.dart` and `test/libmatch/ulf_candidates_test.dart`: 47 passed, 0 failed.
- `python -m unittest scripts/tests/test_audit_exports.py`: 2 passed.
- `dart format`: applied to the touched Dart files.
- `dart analyze` on the eleven touched root-package files: no issues found. On the two touched scanner files: 11 info diagnostics (`curly_braces_in_flow_control_structures`) in `util_index_builder.dart`, none on added lines.
- `dart run saropa_lints scan` on all thirteen files: 37 diagnostics, all in `util_index_builder.dart` and none on added lines; they were left unchanged.
- Full test suite: not run again after these corrections.

### Follow-up test selection and `lib/src` consistency

- `map_lib_to_tests` in `scripts/modules/test_selection.py` also selects the `<name>_<part>_test.dart` files beside a mirrored test that import the source, so a change to `lib/graph/hierarchy_utils.dart` now selects the flatten tests. This replaces the limitation noted in the previous part. Tests are in `scripts/tests/test_test_selection.py`.
- Within the scanner, the `lib/src` rule is one function, `isPackagePrivate` in `tool/scanner/lib/src/package_private.dart`. It is used by the util index, the catalog generator (`generateCatalog`), verification import lookup (`SigIndex.filesDeclaring`, which still parses those files for typedefs) and the test index (`declaredMembers`). Tests are in `tool/scanner/test/catalog/package_private_test.dart`.
- `tool/gen_capabilities.dart` belongs to a different package and `scripts/modules/audit.py` is Python, so each keeps its own copy of the rule, with comments in all three places naming the others. Each has its own test.

Verification:

- `flutter test --no-pub`, full suite: 8516 passed, 0 failed.
- `dart test` in `tool/scanner` on `test/catalog`, `test/catalog_match_test.dart`, `test/libmatch/libmatch_test.dart`, `test/libmatch/ulf_candidates_test.dart`, `test/verify` and `test/tests_delta`: 1384 passed, 2 skipped, 0 failed.
- `python -m unittest` on `scripts/tests/test_test_selection.py` and `scripts/tests/test_audit_exports.py`: 5 passed.
- `dart format`: applied to the touched Dart files.
- `dart analyze` on the eleven touched root-package files: no issues found. On the seven touched scanner files: 14 info diagnostics, none on added lines.
- `dart run saropa_lints scan` on the same eighteen files: 89 diagnostics in four existing scanner files, none on added lines; they were left unchanged.
- Not run: the full scanner test suite, the full audit script, the other Python script tests, and regeneration of the in-repository `CAPABILITIES.md` and scanner catalog.

### Follow-up selection and index format fixes

- `test_selection.py` matches a source path only when a slash or an opening quote precedes it, so `graph/tree.dart` is not found inside `subgraph/tree.dart`. Split parts are found by the `<stem>_*_test.dart` pattern beside the mirrored test, only those files are read, and the docstring states that a part must import the source directly. The test methods have docstrings.
- `libIndexVersion` is 2, so cached or prebuilt indexes that may hold `lib/src` members are rejected. The shipped `tool/scanner/assets/catalog/libindex.json` holds no such member; its version field was updated and its entry in `builtin_catalog.g.dart` re-embedded.
- `tool/scanner/lib/src/package_private.dart` documents that skipping `lib/src` depends on no public file exporting or declaring a `part` from it, and `package_private_test.dart` enforces this on `lib/`.
- A conditional with identical branches in `tool/scanner/lib/src/verify/signatures.dart` was replaced by `f.path`.

Verification:

- `python -m unittest` on `scripts/tests/test_test_selection.py` and `scripts/tests/test_audit_exports.py`: 6 passed.
- `dart test` in `tool/scanner` on `test/catalog`, `test/catalog_match_test.dart`, `test/libmatch/libmatch_test.dart`, `test/libmatch/ulf_candidates_test.dart`, `test/verify` and `test/tests_delta`: 1385 passed, 2 skipped, 0 failed.
- `dart test` on `test/cli_core`, `test/security3` and `test/commands_diag`: 118 passed, 3 skipped, 14 failed. All 14 are in `test/security3`, and each also fails in a clean copy of `HEAD` run outside the repository, where three of those test files gave 15 failures.
- `dart format`: applied to the touched Dart files.
- `dart analyze` on the four touched scanner Dart files and `builtin_catalog.g.dart`: 11 info diagnostics (`curly_braces_in_flow_control_structures`), none on added lines. `saropa_lints` scan: not run in this part.
- Full Flutter suite and full scanner suite: not run.

