# Dogfood fixes: catalog false positives and new rules

Scope: `tool/scanner/assets/catalog/seeds*.json`, new `seeds_dogfood.json`, `tool/scanner/test/catalog/dogfood_rules_test.dart`.
Measured on 5 corpora (wger, Butterfly, aves, rustdesk, smooth-app; `scan --all -j 1`, exe + `SAROPA_SCAN_CATALOG`, no `--resolve`
because the AOT exe cannot locate the SDK for resolution). Raw JSON: scratchpad `rules/before`, `rules/after`.

## Result

| | before | after |
|---|---|---|
| findings >= 0.5 (5 corpora) | 830 | 640 |
| findings, all tiers | 1403 | 1413 (+10 new-rule hits, mapNonNull is 47 at 0.45) |
| hand-labelled precision at >= 0.5 (40 random each, seeds 303 / 404) | 28 TP, 11 FP, 1 U = 70% | 38 TP, 0 FP, 2 U = 95% |

Labels are mine (mechanically valid and behaviour-preserving = TP; compile-breaking or wrong util = FP; semantic caveat = U).
The "after" sample is a fresh draw from the post-fix pool, so n=40 gives roughly +-7 points. Precision gain is bought by
moving type-ambiguous rules under 0.5 until the receiver type is resolved: those TPs are hidden, not lost (see needsResolve).

Per rule, findings >= 0.5 before -> after: list.orDefault 46 -> 0, list.nullIfEmpty 9 -> 0, string.nullIfEmpty 8 -> 0 (17 total, all 0.45),
list.orEmpty 101 -> 70, double.isCloseTo 30 -> 12, num.clampNonNegative 23 -> 0, maxOfMany/minOfMany 27 -> 0, int.modulo 4 -> 0,
datetime.addDays 17 -> 9, averageBy 3 -> 0, json.toIntJson 6 -> 0, isNotListNullOrEmpty 0 (89 at 0.3, was 0.45).

## Per-rule decisions

1. **String vs List receiver** (`list.orDefault`, `list.nullIfEmpty`, `list.isListNullOrEmpty`, `list.isNotListNullOrEmpty`, `string.nullIfEmpty`): the tokens are
   identical for String/List/Map/Set, and no guard can see types. Confidence 0.35 / 0.3 / 0.45 (below the 0.5 tier), `needsResolve: true`,
   `resolvedConfidence` 0.6-0.7. `isNotListNullOrEmpty` keeps a notes warning: the util getter does not promote `x` to non-null.
2. **Null-aware receivers**: `a?.b ?? []` is not `a?.b.orEmpty()` (the latter is `List?`). Added `noNullAwareInReceiver` to list/map/string `orEmpty`,
   `toListIfNotNull`, `toListOrEmpty`, `url.tryParse` and all `num.isNullOrZero/isNotNullOrZero/isGreaterThanZero/isGreaterThanOne/isNullZeroOrNegative`
   (`(c?.v ?? 0) > 0` is `bool`, the util gives `bool?`). Removed 31 `orEmpty` FPs.
3. **isCloseTo**: generic `(a - b).abs() < $3` (hit-test radii, aspect ratios) at 0.3 + needsResolve. New named-tolerance variants
   (`epsilon`, `tolerance`, `precisionErrorTolerance`, `1e-6`, `1e-9`) at 0.6-0.65 in seeds_dogfood.json; they win the overlap over the generic rule.
4. **clampNonNegative ROUNDS and returns int** (3.6 becomes 4): was 23 findings, nearly all doubles (a doc "TP" that was really a value change). receiverType `int`,
   0.4, needsResolve.
5. **maxOfMany/minOfMany** return `num?`, `reduce(max)` returns the element type (typed assignments break): 0.45. **json.toIntJson** (double truncation): 0.45.
   **num.average / averageBy** (double?, empty throws vs null): 0.45. **int.modulo** (`modulo(int,int)` on double angles): 0.45, receiverType int, needsResolve.
6. **Behaviour-changing equivalents**: `add/subtract(Duration(days))` to `addDays` stay at 0.5 with a DST/expiry note; `DateTime(y, m, d + n)` forms drop to 0.45
   (they also reset the time of day); `isBeforeNullable/isAfterNullable` lose promotion: review, 0.55; `list.firstOrCompute`: null fallback guard
   (`holeIsNotNullLiteral`), Iterable receivers, 0.45 + needsResolve; `allEqual == 1` 0.5 and `sumBy fold(0, ..)` 0.55 (empty / num widening).
7. **split rules** (`getEverythingBefore/AfterLast`): `p.split(path).last` on a path context is not String.split. needsResolve + `holeIsSideEffectFree` on the
   separator (drops `RegExp(..)` separators). needsResolve also on `getQueryParameter`, `padWithZeros`, `list.getOrNull/itemAt/second/third/singleOrNull/lastOrNull/limit`.
8. Not fixable in the catalog: **self-definition** (#4 in DOGFOOD.md) and **partial `&&` chains** (#9): need pipeline support (below).

## New rules (seeds_dogfood.json, 20 entries, each with positive + near-miss fixture, parseable fix, honest tier)

- `iterable.groupBy` x3 and `iterable.groupByTransform` x3: `for (final e in xs) m.putIfAbsent(k, () => []).add(e / e.f / f(e))` (block, braceless, typed `<T>[]`).
  Message-only (a loop adding into a pre-filled map is not a drop-in). 5 hits in wger.
- `object.mapNonNull` x2: `x == null ? null : f(x)`, `x != null ? f(x) : null` -> `x.mapNonNull((value) => f(value))`; plain-identifier receiver (a `dynamic` `json[k]` cannot
  call an extension), side-effect-free callee. 0.45 review (idiomatic ternary, closure form is longer): 47 hits, visible with `--all`.
- `string.capitalize` x4: `s.isEmpty ? s : s[0].toUpperCase() + s.substring(1)` (and `isNotEmpty ... : ''`) 0.95 safe (identical incl. empty);
  `... + s.substring(1).toLowerCase()` (two forms) 0.85 review (empty throws).
- `list.takeSafe` x3: `a.sublist(0, min(n, a.length))` (+ `math.min`, swapped) -> `takeSafe(n, ignoreZeroOrLess: false)`, 0.65 review.
- `double.isCloseTo` x5 (named tolerances, item 3).
- Families checked and already covered or without util: firstWhere/orElse null (covered by `iterable.firstWhereOrElse`, 13 hits), `toSet().toList()`, `split().first/last`,
  `reduce(max)`, padLeft, equalsIgnoreCase (`string.isEquals`). No util: startsWithIgnoreCase, startsWithAny, orZero, daysBetween, associateBy, `where().firstOrNull`
  (see `UTIL_GAPS.md`, which also warns that `endsWithAny` checks only the last character).

## Proposals for the pipeline owner (not implemented here)

- `needsResolve: bool` on catalog entries (already written to JSON; unknown keys are ignored today). Findings of such rules are verified with the resolved-type layer
  automatically (core types resolve without `pub get`). Verified: confidence = `resolvedConfidence` (new optional field, default confidence + 0.05); provable mismatch:
  dropped; unresolved: unchanged confidence, `safe` fixes downgraded to `review`.
- `receiverType` on rules whose receiver is not `$1.`-style (`int.modulo`, `maxOfMany($1)`): resolve hole `$1`.
- Skip a finding whose enclosing member is a same-named extension/helper, or when the scanned package is the util source (`flattenedToList`, `cast<T>()`).
- Whole-conjunction matching for `isBetween` / `isNotBetween` / `isCloseTo` so a 4-clause chain is not half-rewritten.

## Tests

`dart test -j 1 test/catalog` passes (1297). `test/catalog/dogfood_rules_test.dart`: 20 rules x (positive, near-miss), 10 real-snippet false-positive regressions that must stay under 0.5,
list-receiver and named-tolerance true positives, needsResolve/confidence invariants. One existing bound changed: `string_rules_test.dart` min confidence 0.5 -> 0.4.
`test/cli_core/catalog_embed_test.dart` fails until `tool/gen_embed.dart` runs (disk 542 rules vs embedded 525).
