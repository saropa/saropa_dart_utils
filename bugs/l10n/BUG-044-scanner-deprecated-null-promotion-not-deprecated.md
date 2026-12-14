# BUG-044: scanner: `deprecated.nullPromotion` calls getters deprecated that are not

**File:** `tool/scanner/assets/catalog/seeds.json`
**Severity:** 🟡 Medium
**Category:** Logic Error
**Status:** Open

---

## Summary

The rule reports `Deprecated getter` at warning severity for `isNullOrEmpty`, `isNotNullOrEmpty` and `isNullOrZero`. A search of `lib/` finds these getters with no deprecation annotation. It is a bare regex, so it also hits same-named members from other packages. All 13 findings were wrong.

## Reproducer

```dart
bool n(String? s) => s.isNullOrEmpty;
```

Result: warning `deprecated.nullPromotion`.

## Suggested Fix

Remove the entry, its `config.dart` default (line 208) and its expectations in `test/robustness/matcher_edge_test.dart` (line 189 on; move that regex-in-string test to another regex rule). If the promotion advice is wanted, rename it to an info-level rule that does not say `Deprecated`, limited to guarded scopes where a `!` follows.

## Expected Results (test both)

Must still be reported:

None for the current rule. Under a replacement info rule: `if (!s.isNullOrEmpty) s!.length;`

Must not be reported (or must not carry an automatic fix, where stated):

```dart
bool n(String? s) => s.isNullOrEmpty;
```

## Local Examples (files on disk)

- Rule: [seeds.json](../tool/scanner/assets/catalog/seeds.json) line 693
- Getters: [string_nullable_extensions.dart](../lib/string/string_nullable_extensions.dart) lines 44, 71; [num_extensions.dart](../lib/num/num_extensions.dart) line 120

## Evidence

Reproduced on 2026-12-04 with the current checkout (pubspec 2.2.1 plus unreleased scanner changes): `dart run bin/saropa_scan.dart scan <scratch project>` from `tool/scanner`. The scratch project has no dependency on `saropa_dart_utils` and no `package_config.json`. The reproducer was reported. Counts come from a source-reading review of one 1,782-finding scan of a consumer app. Nothing there was compiled.
