# BUG-045: scanner: `iterable.none` fix can clash with `package:collection` `none`

**File:** `tool/scanner/lib/src/fix/imports.dart`
**Severity:** 🟢 Low
**Category:** Logic Error
**Status:** Open

---

## Summary

`package:collection` already provides `Iterable.none`. In a file that imports it, adding the `saropa_dart_utils` import for the same member name risks an ambiguous extension member error. 29 flagged files in the reviewed scan import `package:collection`. The rule is `safe`.

## Reproducer

```dart
import 'package:collection/collection.dart';
bool m(List<int> l) => !l.any((e) => e > 0);
```

Expected from current rules: `iterable.none` with an added import (the finding without the collection import was reproduced).

## Suggested Fix

When the file imports `package:collection/collection.dart`, keep the finding and rewrite to `.none(...)` with no added import.

## Expected Results (test both)

Must still be reported:

```dart
bool m(List<int> l) => !l.any((e) => e > 0); // no collection import: fix adds the utils import
```

Must not be reported (or must not carry an automatic fix, where stated):

With the collection import: the fix must add no `saropa_dart_utils` import.

## Local Examples (files on disk)

- Rules: [seeds.json](../tool/scanner/assets/catalog/seeds.json) line 443; [seeds_collections.json](../tool/scanner/assets/catalog/seeds_collections.json) line 957
- Helper: [iterable_none_extensions.dart](../lib/iterable/iterable_none_extensions.dart) line 21
- Import insertion: [imports.dart](../tool/scanner/lib/src/fix/imports.dart)

## Evidence

The compile clash was not run. It is a source-reading conclusion.
