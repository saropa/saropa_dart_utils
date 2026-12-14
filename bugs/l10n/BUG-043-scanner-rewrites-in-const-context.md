# BUG-043: scanner: getter and method rewrites offered inside const expressions

**File:** `tool/scanner/lib/src/match/matcher.dart`
**Severity:** 🟢 Low
**Category:** Logic Error
**Status:** Open

---

## Summary

Extension calls are not constant expressions. The scanner offers them inside const contexts, where the rewrite does not compile. Seen wrong: `num.degreesToRadians` 3, `num.isBetween` 1 (a const constructor `assert`).

## Reproducer

```dart
class Q { const Q(this.v) : assert(v >= 0 && v <= 10); final int v; }
```

Result: `num.isBetween`, `[fix:review]`.

## Suggested Fix

Drop any finding whose range lies in a const context: a `const` variable initializer, a `const` expression, a const constructor initializer or `assert`, an annotation argument, or a default parameter value.

## Expected Results (test both)

Must still be reported:

```dart
bool p(int v) => v >= 0 && v <= 10;
```

Must not be reported (or must not carry an automatic fix, where stated):

```dart
class Q { const Q(this.v) : assert(v >= 0 && v <= 10); final int v; }
const double r = 90 * 3.141592653589793 / 180;
```

## Local Examples (files on disk)

- Rules: [seeds_misc.json](../tool/scanner/assets/catalog/seeds_misc.json) line 6
- Matcher: [matcher.dart](../tool/scanner/lib/src/match/matcher.dart)
- Helper: [num_range_extensions.dart](../lib/num/num_range_extensions.dart) line 34

## Evidence

Reproduced on 2026-12-04 with the current checkout (pubspec 2.2.1 plus unreleased scanner changes): `dart run bin/saropa_scan.dart scan <scratch project>` from `tool/scanner`. The scratch project has no dependency on `saropa_dart_utils` and no `package_config.json`. The `assert` case was reported. The `const` variable case was not scanned. Counts come from a source-reading review of one 1,782-finding scan of a consumer app. Nothing there was compiled.
