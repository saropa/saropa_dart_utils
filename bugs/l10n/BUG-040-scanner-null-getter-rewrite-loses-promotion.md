# BUG-040: scanner: null/zero getter suggestions drop Dart null promotion

**File:** `tool/scanner/assets/catalog/seeds_misc.json`, `tool/scanner/lib/src/match/matcher.dart`
**Severity:** 🟡 Medium
**Category:** Logic Error
**Status:** Open

---

## Summary

`num.isNullZeroOrNegative`, `isGreaterThanZero`, `isNullOrZero`, `isNotNullOrZero` and `isGreaterThanOne` are suggested where the code after the check needs the operand promoted to non-null. The rewrite then fails to compile. 59 findings in these five rules were wrong, almost all for this reason (30, 14, 12, 2, 1). The finding's `why` text admits no promotion, but the finding and its fix are still emitted.

## Reproducer

```dart
int f(int? n) {
  if (n == null || n <= 0) return 0;
  return n + 1; // needs promotion
}
```

Result: `num.isNullZeroOrNegative`, `[fix:review]`.

## Suggested Fix

Drop the finding when the captured operand is a local or parameter (promotable) and its name is used again in the guarded scope: the `then` branch, the right side of `&&`/`||`, or, for an early `return`/`continue`/`throw`, the rest of the block. A conservative first step that needs no scope analysis: drop it when the match is an `if` condition and the captured name occurs again later in the same enclosing block.

## Expected Results (test both)

Must still be reported:

```dart
bool a(int? n) => n == null || n <= 0; // value only, no later use
```

Must not be reported (or must not carry an automatic fix, where stated):

```dart
int f(int? n) { if (n == null || n <= 0) return 0; return n + 1; }
int g(int? n) => n != null && n > 0 ? n.abs() : 0;
```

## Local Examples (files on disk)

- Rules: [seeds_misc.json](../tool/scanner/assets/catalog/seeds_misc.json) lines 427, 493, 559
- Helpers: [num_extensions.dart](../lib/num/num_extensions.dart) line 120
- Guard hook: [guards.dart](../tool/scanner/lib/src/match/guards.dart) `guardsPass` (line 42)

## Evidence

Reproduced on 2026-12-04 with the current checkout (pubspec 2.2.1 plus unreleased scanner changes): `dart run bin/saropa_scan.dart scan <scratch project>` from `tool/scanner`. The scratch project has no dependency on `saropa_dart_utils` and no `package_config.json`. The reproducer was reported. Counts come from a source-reading review of one 1,782-finding scan of a consumer app. Nothing there was compiled.
