# Dogfood: does the scanner find real opportunities in real app code?

Run 2026-12-01. Scanner built from `tool/scanner` (v0.1.0, private copy, `dart compile exe`), `-j 1`, `nice -n 10`,
shallow GitHub clones (they worked; no pub-cache fallback needed). All runs on throwaway copies, nothing written into corpora.
Full label tables (113 rows, file:line + justification): `$SCRATCH/DOGFOOD_labels.md`
(`/tmp/claude-0/-home-user-saropa-dart-utils/14bed94a-6c3c-51de-8f07-b9a85b4a63ba/scratchpad/DOGFOOD_labels.md`).
Raw JSON per repo/command: `$SCRATCH/out/`.

## Corpus (non-generated .dart only)

| repo | kind | files | kLOC | scan (all) | scan >=0.5 | libmatch default / loose | dupes findings |
|---|---|---|---|---|---|---|---|
| flutter/gallery | app | 191 | 85 | 25 | 21 | 0 / 0 | 124 |
| flutter/samples | app | 418 | 159 | 20 | 8 | 0 / 1 | 1592 |
| wger-project/flutter | app | 692 | 142 | 306 | 176 | 0 / 9 | 167 |
| openfoodfacts/smooth-app | app | 791 | 139 | 176 | 67 | 0 / 6 | 186 |
| deckerst/aves | app | 907 | 114 | 279 | 194 | 0 / 1 | CRASH |
| zulip/zulip-flutter | app | 313 | 181 | 154 | 57 | 0 / 0 | 97 |
| LinwoodDev/Butterfly | app | 467 | 112 | 397 | 261 | 1 / 1 | 353 |
| immich-app/immich (mobile) | app | 861 | 96 | 191 | 94 | 0 / 1 | 476 |
| AppFlowy-IO/AppFlowy | app | 1976 | 306 | 416 | 199 | 0 / 6 | 1422 |
| rustdesk/rustdesk (flutter) | app | 175 | 85 | 243 | 130 | 1 / 2 | CRASH |
| cfug/dio | pkg | 156 | 23 | 47 | 22 | 0 / 0 | 30 |
| rrousselGit/riverpod | pkg | 1470 | 166 | 74 | 25 | 5 / 5 | 517 |
| felangel/bloc | pkg | 606 | 45 | 32 | 19 | 1 / 1 | 35 |
| dart-lang/core | pkg | 357 | 93 | 87 | 59 | 0 / 0 | 189 |
| dart-lang/http | pkg | 354 | 127 | 46 | 25 | 0 / 0 | 961 |
| **total** | 10 apps + 5 pkgs | 9734 | 1873 | 2493 | 1357 | 8 / 33 | 6149 (1394 clusters) |

"scan >=0.5" = default display tier; low-priority (test/example) findings are all <0.5 so every >=0.5 finding is production code.

## Headline numbers

- Catalog scan, default tier: 1357 findings / 1873 kLOC = 0.72 per kLOC (apps 0.85, packages 0.33); with `--all` 1.33 per kLOC.
  Spread across apps is 20x: Butterfly 2.3, aves 1.7, rustdesk 1.5, wger 1.2 vs flutter/samples 0.05, zulip 0.3. 116 distinct rules fire, only 35 reach 10+ hits.
- Precision (my labels, reading source): catalog >=0.5 **33 TP / 5 FP / 2 unsure of 40 = 82%** (the sample is rule-stratified; the
  16 purely random picks gave 11/16 = 69%, so expect ~70-80% overall). Catalog <0.5 (12 sampled): 4 TP / 4 unsure / 4 FP = ~35-65%.
  libmatch loose: 13 TP / 5 U / 15 FP of 33 = 39%; **exact tier 11/11 TP (but 5 are test code), near tier 2/22 TP**.
  dupes balanced: **4 TP / 3 U / 33 FP of 40 = 10%** (generated bindings, docs translations, UI snippets, test data dominate).
- Estimated real, mechanically valid replacements: ~0.5 per kLOC in apps (~950-1100 across the corpus), but ~34% of the >=0.5 findings are
  one-token swaps (`?? []`, `isBetween`, `Uint8List.fromList`, `replaceAll(x,'')`), and 92 are wrong-type FPs (list.orDefault on String).
- Spread: 710 distinct files hold a >=0.5 finding (7% of files). Only 132 of all findings have fix safety `safe`; 2321 are `review`.
- libmatch default preset is nearly silent on real apps: 8 findings in 1.87M LOC (0 in 9 of 15 repos). `--preset loose --include-unproven` gives 33.
- Cost: scan 0.8-7.0 s per repo, libmatch 3-12 s, dupes 0.2-6.9 s; 173 s total for all three on 15 repos. Peak RSS: scan 141 MB,
  libmatch 117 MB (205 MB on flutter/samples with loose), dupes 248 MB (http). Memory/time are a non-issue.
- Tool bugs found: `dupes` crashes with `RangeError (start): Invalid value ... -19` on deckerst/aves (exit 2) and `-15` on rustdesk (exit 2), no partial output.
  `scan` prints "library match skipped: no util index" unless `--lib`/catalog index is found, so `scan` never includes libmatch results by default here.

## Top 15 util members found (>=0.5, production code; count / repos)

1. ListDefaultEmptyExtensions.orEmpty 149/12 (`?? []`)  2. NumRangeExtensions.isBetween 105/15  3. ListLowerExtensions.orDefault 92/11 (**all String ternaries, FP**)
4. NumRangeExtensions.isNotBetween 40/6  5. IntListExtension.toUint8List 40/9  6. IterableNoneExtensions.none 37/10  7. GeneralIterableExtensions.sortBy 36/8
8. StringManipulationExtensions.removeAll 35/10  9. IterableSumByExtensions.sumBy 35/8  10. StringAnalysisExtensions.containsIgnoreCase 33/6
11. DoubleCloseToExtensions.isCloseTo 30/3  12. DateTimeArithmeticExtensions.addDays 27/6  13. StringExtensions.nullIfEmpty 27/8
14. NumMoreExtensions.clampNonNegative 27/6  15. UriExtensions.getQueryParameter 27/6.
Next: countWhere, startOfDay, degreesToRadians, firstWhereOrElse, getEverythingBefore/AfterLast, flatten. (Low tier adds string.orEmpty 424 and isNotListNullOrEmpty 165.)

## Top 10 false-positive patterns (rule id: fix)

1. `list.orDefault` / `list.nullIfEmpty` / `list.orEmpty` fire on String receivers (`name.isEmpty ? fallback : name`; 92 orDefault hits, 12/12 resolved receivers were String).
   Fix: require resolved List type (use `--resolve` by default) or move String variants to `string.orDefault`; String.nullIfEmpty also trims by default, so suggestion changes behaviour.
2. `list.isNotListNullOrEmpty` / `isListNullOrEmpty` (190) on Strings/Maps, and the util loses null promotion; the catalog itself marks the isNullOrEmpty family deprecated. Fix: drop rules or gate on type + warn.
3. `double.isCloseTo` for hit-test / proximity thresholds (`(a-b).abs() < hitRegion`, Butterfly thumbnail.dart:55); util adds a relative tolerance. Fix: only when the threshold name matches epsilon/tolerance/precision.
4. Self-definition: scanner proposes replacing the library's own helper (collection `flattenedToList`, riverpod `cast<T>()` helpers). Fix: skip a finding whose enclosing member is a same-named extension/helper, or when the scanned package is the util source.
5. libmatch near tier (diverges): token-shape matches with no semantic link (where+contains vs intersection, Map.map to MapEntry vs aggregateByKeys, string cleanup vs stripHtmlTags). 15 of 22 FP. Fix: require name/identifier overlap or the util's proof, hide near tier by default.
6. dupes in generated code (`*bindings*.dart`, FFI/JNI, 14 of 40 sampled clusters). Fix: skip files with `GENERATED CODE` header, `bindings`, `.g.dart`, `pedometer_bindings_generated`.
7. dupes in docs translations (`website/i18n/<lang>/...` riverpod, 14-way clusters) and screenshot/test_data fixtures. Fix: default exclude `website/`, `i18n/`, `test_data/`, `example*/`.
8. dupes on 1-5 line expression/UI fragments (`Scaffold(...)`, padding, `sharedBlock(dynamic)`). Fix: raise min tokens for expression blocks, require >=2 files and a non-widget-tree body, drop `dynamic` signatures.
9. Partial-chain matches: `isBetween`/`isNotBetween`/`isCloseTo` replace one clause of a 3-4 clause `&&` chain, leaving mixed code (aves math_utils.dart:44). Fix: match the whole conjunction or skip.
10. Behaviour-changing "equivalents": `.map().average` to `averageBy` (empty: throws vs null), `add(Duration(days))` to `addDays` in expiry/timeouts (calendar vs 24h), `sum` on empty. Fix: lower confidence/`review` and mention in message; skip when the Duration is used as a timeout/expiry.

## Top 15 missed idiom families = work queue (regex over all non-test, non-generated files; "cov" = covered by any finding)

| # | idiom | count (cov) | util / action |
|---|---|---|---|
| 1 | `m.putIfAbsent(k, () => []).add(v)` loop | 18 (0) | `groupBy` / `groupByTransform`; wger has 7 |
| 2 | `for (..) { out.add(..) }` list-building loops | 102 (0) | map/where/whereIndexed/expand; needs loop-to-pipeline rule |
| 3 | `for (..) { map[k] = v }` map-building loops | 108 (0) | `toMap`/`mapEntries`/`associateBy`-style; no util named associateBy exists, gap |
| 4 | `return x == null ? null : f(x)` | 23 (0) | `mapNonNull` (libmatch caught only 1) |
| 5 | `firstWhere(..., orElse: () => null)` | 8 (0) | `firstWhereOrElse`/firstWhereOrNull; AppFlowy x7 |
| 6 | `s.toLowerCase().startsWith/endsWith(..)` | 18 (0) | no `startsWithIgnoreCase`/`endsWithIgnoreCase` in lib: add util + rule |
| 7 | `a.startsWith(x) \|\| a.startsWith(y)`, `contains(a) \|\| contains(b)` | 16 (0) | `endsWithAny` exists, `startsWithAny` missing; containsAny on lists only |
| 8 | `.where(p).firstOrNull` / `.where(p).first` | 14 (0) | `firstWhereOrNull`/`firstWhere` |
| 9 | `x ?? 0`, `?? 0.0` numeric default | 475 (22) | no `orZero` util; library gap, rule only if added |
| 10 | `.toString().padLeft(2,'0')` | 36 (13) | `padWithZeros` (receiver-type gaps, 23 missed) |
| 11 | `DateTime.now().difference(x).inDays` | 9 (0) | no `daysBetween` found in lib: gap |
| 12 | `x.sublist(0, min(n, len))`, `min(max(a,b),c)` | 8 (0) | `takeSafe` / `forceBetween` |
| 13 | `.toSet().toList()` | 11 (4) | `distinct`/unique |
| 14 | `split(x).first/last`, `reduce(max/min)`, `Uri.queryParameters[` | 47(35)/44(32)/67(36) | getEverythingBefore/After, maxOfMany, getQueryParameter: partial cover, receiver typing misses ~1/3 |
| 15 | `s[0].toUpperCase() + s.substring(1)` | 6-9 (2) | `capitalize` |

Non-misses: `x == null \|\| x.isEmpty` (184, 0 cov) is deliberate (util getter deprecated for null promotion); `substring(0, n)` (92) is almost all index slicing, not truncation (0 hits of the guarded `length > n ? substring : s` form).
Hand-scan method note: I did not read 15 files per corpus; I ran ~50 idiom regexes over every non-test file and read contexts of ~35 hits.

## Verdict

- For its stated purpose (finding util opportunities in real app code) the catalog scan works and is cheap, but the payoff is thin: real, correct hits exist (~0.5 per kLOC in
  hand-written apps, ~0.2 in well-tooled packages), and ~1/3 are trivial `?? []`-style swaps that nobody will import a library for. The valuable hits are the semantic ones:
  `where().length`, `none`, `sortBy`, `containsIgnoreCase`, `sumBy`, `startOfDay`, `firstWhereOrElse`, `getEverythingBefore`, `degreesToRadians`.
- Where it pays: apps with hand-rolled string/date/collection glue (Butterfly, aves, rustdesk, wger, AppFlowy: 0.65-2.3 per kLOC). Where it does not: sample/showcase and
  UI-framework code (gallery, samples, zulip: <=0.3 per kLOC) and well-factored packages that already use `collection`.
- libmatch is not delivering on the "finds copies of util implementations" claim for real apps: 8 findings (default) or 33 (loose) in 1.87M LOC; the exact tier is accurate
  but rare (11, mostly tests and `cast<T>()` helpers), the near tier is mostly noise. dupes is a refactoring-hint tool, not a util finder, 10% precision unless generated/docs/test paths are excluded, and it crashes on 2 of 14 repos.
- Priorities: (1) fix the String-vs-List receiver rules (removes ~280 FPs, the largest accuracy win); (2) default-exclude generated/docs/test_data for dupes and fix the RangeError;
  (3) add rules for the 8 uncovered families above that already have util members (groupBy loop, orElse null, mapNonNull, where().firstOrNull, toSet().toList()); (4) add missing utils
  (startsWithIgnoreCase, startsWithAny, daysBetween, orZero) since the idioms are common; (5) rerun this corpus with `--resolve` to see how much of the FP set it removes.
