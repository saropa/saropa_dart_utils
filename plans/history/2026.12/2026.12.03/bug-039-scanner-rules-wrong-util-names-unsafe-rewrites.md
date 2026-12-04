# BUG-039: scanner catalog — wrong `util` class names, and `safe` rules whose rewrite can fail to compile or change behavior

**File:** `tool/scanner/assets/catalog/seeds.json`, `seeds_collections.json`, `seeds_string.json`, `seeds_datetime.json`
**Severity:** 🟡 Medium
**Category:** Logic Error
**Status:** Closed

---

## Summary

Some catalog entries name extensions that do not exist. Some rules marked `safe` can produce code that does not compile or behaves differently.

---

## Wrong `util` class names (`seeds.json`)

| Rule id | `util` in catalog | Declared in `lib/` |
|---|---|---|
| `list.orEmpty` | `ListDefaultEmptyExtensions` | `ListDefaultEmptyExtension` |
| `map.orEmpty` | `MapDefaultEmptyExtensions` | `MapDefaultEmptyExtension` |
| `iterable.takeLast`, `iterable.dropLast` | `IterableMoreExtensions` | `IterableTakeDropLast` |
| `iterable.countWhere`, `iterable.containsAll` | `IterableExtensions` | `GeneralIterableExtensions` |

---

## Rules

Reproduced with `saropa_scan scan` on a scratch project:

| Rule | Input | Result |
|---|---|---|
| `string.isEquals` (`safe`) | `a?.name.toLowerCase() == x.toLowerCase()` | `[fix:safe]` offers `a?.name.isEquals(x, normalizeApostrophe: false)`, a `bool?` where a `bool` was |
| `iterable.countWhere` (`safe`) | `List<int?> l; l.where((e) => e == null).length` | `[fix:safe]` offers `l.countWhere(...)`; the extension is declared `on Iterable<T>` with `T extends Object`, so it does not compile |
| `map.ensureKey` (`safe`) | `if (!m.containsKey('k')) m['k'] = await h();` | No automatic fix (the matcher rejects it), but the message still suggests `ensureKey`, whose `V Function() ifAbsent` cannot await |
| `string.splitIntoLines` (`safe`) | `s.split(RegExp(r'\r\n\|\r\|\n'))` | `[fix:safe]`; for `''` the util returns `const <String>['']`, so a later `add` or `removeLast` throws `UnsupportedError` |

From source, not scanned:

- `datetime.isYesterday` and `datetime.isTomorrow` (`safe` for the `isSameDay(DateTime.now().subtract/add(...))` forms): the utils step calendar fields, the manual forms step 24 hours, so results differ around DST changes.

---

## Suggested Fix

- Correct the six `util` names and add a test that every `util` resolves to a declaration in `lib/`.
- Mark the rules above `review`, or add guards (reject `?.` receivers, `await` in the value hole).

---

## Related

`isqrt` overflow at max `int` is tracked in `BUG-005-isqrt-int64-overflow-isPrime-wrong.md`.

---

## Changes Made

- Six `util` names in `seeds.json` corrected; `tool/scanner/test/catalog/seed_util_resolution_test.dart` checks every seed `util` against its import (part files included) and pins the tiers below.
- `review` instead of `safe`: `iterable.countWhere` (both files), `string.splitIntoLines`, the `isSameDay` forms of `datetime.isYesterday` / `isTomorrow`, `url.removeQuery`, `url.stripFragment`.
- Guards: `string.isEquals` rejects `?.` on either operand; `map.ensureKey` uses the new `holeHasNoAwait` guard, so an awaited value produces no finding and no message.
- Reasons and notes updated for the library fixes; embedded catalog regenerated.
- Tests: `tool/scanner/test/catalog/collections_rules_test.dart`, `string_rules_test.dart`, `seed_util_resolution_test.dart`, e2e goldens regenerated.

---

## Commits

- `6975d5b` (fix, tests, CHANGELOG)
