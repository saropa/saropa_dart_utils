# BUG-042: scanner: type-ambiguous rules match receivers whose types the helper cannot take

**File:** `tool/scanner/assets/catalog/seeds*.json`
**Severity:** 🔴 High
**Category:** Logic Error
**Status:** Open

---

## Summary

Several rules match on token shape alone, some at `safe`. Wrong findings: `datetime.isSameDayMonth` 22, `isSameDay` 7, `startOfDay` 3, `isUnixEpochDate` 1 (receiver or argument is not `DateTime`); `string.compressSpaces` 22 (helper returns `String?`, the original is `String`); `num.sum` 9 (returns `num` where `int`/`double` is needed); `iterable.sortBy` 8 (`int`/`double` key does not satisfy `K extends Comparable<K>`); `string.isEqualsAny` 5, `isContainsAnyInList` 5, `isStartsWithAny` 1, `hex.bytesToHex` 1 (`Set`/`Iterable` passed where `List` is required); `lib.iterable.firstWhereOrElse` 1 (`null` for a non-nullable `orElse`). One `datetime.isBetween` site changed its boundary behavior.

## Reproducer

```dart
class O { int? month; int? day; }
bool g(O a, O b) => a.month == b.month && a.day == b.day;      // isSameDayMonth, fix:safe
void j(List<(int, int)> l) { l.toList()..sort((a, b) => a.$1.compareTo(b.$1)); } // sortBy, fix:safe
double q(List<double> l) => l.fold(0.0, (a, b) => a + b);      // num.sum
String h(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim(); // compressSpaces
```

## Suggested Fix

1. Mark these rules `needsResolve: true` so a proven type mismatch drops the finding and an unresolved type removes `safe`.
2. `sortBy`: require a key whose static type is `Comparable<itself>` (`String`, `DateTime`, `num`); `int`/`double` keys drop.
3. `num.sum`: match only when the expected type is `num`, or the element type is `num`.
4. `compressSpaces`: put `?? ''` in the replacement.

## Expected Results (test both)

Must still be reported:

```dart
bool a(DateTime x, DateTime y) => x.month == y.month && x.day == y.day;
void b(List<String> l) { l.toList()..sort((a, b) => a.compareTo(b)); } // key rule: String key
num c(List<num> l) => l.fold<num>(0, (a, b) => a + b);
```

Must not be reported (or must not carry an automatic fix, where stated):

The four reproducer lines above. For `compressSpaces`, report is allowed only if the replacement compiles as `String`.

## Local Examples (files on disk)

- Rules: [seeds_datetime.json](../tool/scanner/assets/catalog/seeds_datetime.json) lines 6, 45, 731; [seeds_collections.json](../tool/scanner/assets/catalog/seeds_collections.json) lines 621, 795; [seeds_string.json](../tool/scanner/assets/catalog/seeds_string.json) lines 575, 629, 1291
- Signatures: [iterable_extensions.dart](../lib/iterable/iterable_extensions.dart) line 216; [num_iterable_extensions.dart](../lib/num/num_iterable_extensions.dart) line 5; [string_text_extensions.dart](../lib/string/string_text_extensions.dart) line 53; [date_time_comparison_extensions.dart](../lib/datetime/date_time_comparison_extensions.dart) line 224

## Evidence

Reproduced on 2026-12-04 with the current checkout (pubspec 2.2.1 plus unreleased scanner changes): `dart run bin/saropa_scan.dart scan <scratch project>` from `tool/scanner`. The scratch project has no dependency on `saropa_dart_utils` and no `package_config.json`. `isSameDayMonth` and `sortBy` came out `fix:safe`; `num.sum` and `compressSpaces` came out `fix:review`. Types were unresolved in the scratch run; behavior with a resolved package config was not run. Counts come from a source-reading review of one 1,782-finding scan of a consumer app. Nothing there was compiled.
