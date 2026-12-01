# saropa_scan real-world validation

Date 2026-12-01. Binary: AOT exe built from a private copy of `tool/scanner`, catalog = that copy's `assets/catalog` (seeds.json + generated.json).
Targets (read-only): `/home/user/saropa/saropa_lints`, `/home/user/saropa/saropa_drift_advisor`. `scan` used `--no-log`; `dupes` has no `--no-log` flag, so it ran on a tar copy (nothing was written into the clones).
Method: 15 findings per top-5 rule sampled at random (seed 1) and judged by reading the surrounding source (declared type of the receiver, null-aware semantics). The two repos were pooled.
Judgement = would the suggested rewrite compile and keep behaviour. Neither repo depends on `saropa_dart_utils`, so every fix also needs a new dependency. That is not counted as a false positive.

## 1. Performance

| repo | .dart files scanned | scan time | scan findings | dupes time | dupes findings |
|---|---|---|---|---|---|
| saropa_lints | 3731 | 43.2 s (about 86 files/s) | 461 | 2.2 s | 4437 warning lines, 5449 total (499 distinct messages, 125 distinct count/file-spread pairs) |
| saropa_drift_advisor | 105 | 4.2 s | 46 | 0.08 s | 50 |

- `scan` is about 20x slower than `dupes` per file, so the matcher is the cost, not parsing. The drift run is 40 ms/file against 11.6 ms/file for lints, which suggests a fixed start-up cost of about 3 s.
- All scan findings are `info`, kind `replaceable`. Of lints' 461, 460 carry a fix. All of them are `review` or `safe` only through the catalog's own label.
- Test, example and tool code is down-weighted to confidence 0.35-0.45 (`--low-priority low`). That works, but `example/lib/**` holds deliberately bad fixture code, so it is still noise.

## 2. Findings by rule (lints + drift)

| rule | lints | drift | total |
|---|---|---|---|
| string.orEmpty | 144 | 28 | 172 |
| iterable.none | 68 | 0 | 68 |
| string.removeAll | 59 | 3 | 62 |
| list.addNotNull | 49 | 3 | 52 |
| iterable.countWhere | 39 | 3 | 42 |
| list.containsAny | 30 | 0 | 30 |
| list.nullIfEmpty | 18 | 4 | 22 |
| list.orEmpty | 12 | 2 | 14 |
| map.orEmpty | 8 | 0 | 8 |
| iterable.sumBy | 6 | 0 | 6 |
| other (startOfDay 4, percentageOf 4, addHours 4, clampNonNegative 3, ...) | 26 | 3 | 29 |

## 3. Per-rule precision (15-sample)

| rule | TP | FP | precision | verdict |
|---|---|---|---|---|
| iterable.none | 15 | 0 | 100% | Good. `!x.any(p)` becomes `x.none(p)`. |
| iterable.countWhere | 15 | 0 | 100% | Good. A few multi-line chains come out badly formatted (`scroll_rules.dart:618`). |
| string.removeAll | 15 | 0 | 100% | Good. The `removeAll` implementation is a plain `replaceAll(p, '')`. Rewrapping of multi-line chains is cosmetic (`naming_style_rules.dart:1996`). |
| string.orEmpty | 7 | 8 | 47% | Population estimate: at most 47%, because 91 of 172 snippets contain `?.` (53%) and are all behaviour changes. |
| list.addNotNull | 5 | 10 | 33% | A full read of the 52 hits found about 31 `Set` receivers and about 17 `List`. |

Wider look at the rest of the catalog (not formally sampled, but receiver types were read):
- list.containsAny: 0 of about 25 type-checked hits are real. Every receiver was a `String` or a `Set<String>`. It is the worst rule.
- list.nullIfEmpty: about 3 of 22 are real. The rest are `String` (`.trim()` results, 8 hits) or `Set`.
- map.orEmpty: 0 of 8. `_categoryToRules[x] ?? {}` is a `Map<_, Set<_>>`, so `{}` is a Set.
- list.orEmpty: good (`byImpact[x] ?? []` on a `Map<_, List<_>>`).
- num.percentageOf: good. The rewrite is identical for int operands.
- iterable.sumBy: wrong. `reduce((a,b)=>a+b)` throws on an empty list, `sumBy` returns 0, and all 6 hits are in example fixtures.
- datetime.startOfDay: all 4 hits are in example fixtures.

### False-positive patterns

| # | pattern | rules | evidence |
|---|---|---|---|
| P1 | Null-aware chain swallowed. `a?.b() ?? ''` becomes `a?.b().orEmpty()`. Dart short-circuits the whole chain, so the result is `null` when `a` is null, not `''`. This changes behaviour and the type stays `String?`. | string.orEmpty | 91 of 172 snippets. Examples: `snapshot_handler.dart:399` `nowRow[col]?.toString()`, `accessibility_rules.dart:4547`, `class_constructor_rules.dart:1175` `repParam.name?.lexeme`, `sql_handler.dart:189`. |
| P2 | Receiver type never checked (`receiverType` is ignored in the token matcher), so Set and String receivers are accepted for List-only extensions. | list.addNotNull, list.containsAny, list.nullIfEmpty, map.orEmpty | `uris.add(uri)` where `uris` is `Set<String>`. `value.contains(pat)` where `value` is a `String`. `feature.isEmpty ? null : feature` where `feature` is a `String`. |
| P3 | `dynamic` receiver. `Map<String,dynamic>[k] ?? ''` gives `dynamic`, and extensions do not apply to it, so the fix does not compile. | string.orEmpty | `analytics_handler.dart:383` (about 33 snippets with `[` need checking). |
| P4 | Intentionally bad fixture code reported as real | all | `example/lib/**` (`*_fixture.dart`): sumBy, startOfDay, none, orEmpty. |
| P5 | Fix text reflowed. Multi-line matches are replaced by long single-line or oddly wrapped text. | string.removeAll, iterable.countWhere | Cosmetic only. |

## 4. `dupes` cluster validity

Overall: not usable on a repo of lints' size. Reported `across N file(s)` counts reach 264 occurrences / 67 files, and the cluster sizes are implausible for a 0.85 similarity threshold.

| cluster (repo) | verdict | note |
|---|---|---|
| 176x / 155 files `sharedBlock(target)` (lints fixes) | Real, but boilerplate | The `builder.addSimpleReplacement(SourceRange(...), replacement)` tail of every quick-fix. Extractable, but the reported span starts at the closing braces. |
| 79x / 74 files `sharedAddSimpleReplacement` | Real | Same boilerplate. |
| 264x / 67 files `sharedBlock` (lints) | False | The sampled location is a `for ... break` loop in a fix file. Other members are unrelated code. This looks like chained near-miss merging. |
| 238x / 68 files `sharedContains` | False | The sampled location is `main()` in `bin/accuracy_report.dart`, unrelated to the rest of the cluster. |
| 234x / 36 files `sharedAtNode` | False | The sampled span is closing braces plus a doc-comment header. |
| 143x / 23 files `sharedAny` | Weak | One `_x.any((p) => p.hasMatch())` guard idiom. |
| 112x / 53 files, 60x (`cross_file_analyzer`, `class_metrics`) | Weak | Common idiom, similar shape only. |
| drift `sharedWrite` (3 handlers: `res.write(jsonEncode({error: message})); await res.close();`) | Real | Good extraction. |
| drift `sharedError`/`sharedResult` (`vm_service_bridge.dart`, 9-11x in one file) | Weak | One-line `ServiceExtensionResponse.error/result(...)` calls. Reported as `warning`. |
| drift `sharedAdd` (`drift_debug_import.dart:453` + `compare_handler.dart:386`) | False | `errors.add('Row...')` against `changes.add('-- WARNING...')`. |
| drift `sharedFirstMatch` / `sharedBlock(colMapB)` / `sharedToString` | Weak | `RegExp(...).firstMatch(...)` with different regexes, and the `?.toString() ?? ''` idiom. |

Of 8 lints clusters sampled, 2 were real and 6 weak or false. Of 7 drift clusters, 1 was clearly real and 3 weak.
Other defects in `dupes` output:
- The summary line says `N finding(s) in 0 file(s)`. The file count is not filled in.
- The `params` listing shows `dynamic` for every untyped parameter.
- Every clone is `warning` severity.
- There is no `--no-log` flag, so the command always writes `.saropa_scan/` into the scanned root.
- There is no cluster id in the text output. Occurrences are listed flat, so a 264-member cluster prints 264 lines.

## 5. Recommended fixes

Catalog (`tool/scanner/assets/catalog/seeds.json`):

| rule id | change |
|---|---|
| `string.orEmpty` | Add a negative guard: skip when `$1` contains `?.` (or `?[`). Alternatively rewrite to `($1).orEmpty()` with a note, but only with a resolved type. Set confidence to 0.4 until resolved types are available. Expected effect: removes about 53% of hits (all P1). |
| `list.containsAny` | Set `confidence` to 0.2 and `safety: review`, or disable until type-verified. The pattern `$1.any(($2) => $3.contains($2))` matches `String.contains` and `Set.contains`. |
| `list.nullIfEmpty` | Require a `List` receiver (the pattern `$1.isEmpty ? null : $1` also matches `String` and `Set`). Disable until type-verified. |
| `list.addNotNull` | Disable for non-`List`. Either add a `Set` extension to the utils package and a separate `set.addNotNull` rule, or keep this rule gated on a resolved `List`. |
| `map.orEmpty` / `list.orEmpty` | The `?? {}` pattern is ambiguous (Map or Set). Require `Map` from the resolved receiver. `?? []` is fine for lists. |
| `iterable.sumBy` | Remove or fix the `reduce((a,b)=>a+b)` to `sumBy((e)=>e)` rewrite. It changes empty-list behaviour (throws becomes 0). Restrict to `fold` forms. |
| `datetime.startOfDay` | Leave as is. |
| `iterable.none`, `iterable.countWhere`, `string.removeAll` | Keep. Optional: when a hit spans multiple lines, preserve the original line breaks. |

Matcher and resolve code (`tool/scanner/lib/src/match/token_matcher.dart`, `lib/src/resolve/type_verifier.dart`, `lib/src/resolve/resolve.dart`):
1. `receiverType` in the catalog is not enforced. `type_verifier.dart` exists but is not applied in the exe path (see `lib/src/resolve/WIRING.md`). Wire it in, and until it is wired, downgrade any rule with `receiverType` other than `String`/`Iterable<T>`.
2. Add a structural check for null-aware chains in `token_matcher.dart`: when `$1` of a `$1 ?? literal` pattern contains `?.` or `?[`, drop the match. This alone fixes P1.
3. Skip `*_fixture.dart` and `example/**` by default (`lib/src/config.dart` and `lib/src/discovery.dart`), rather than only lowering confidence.
4. `dupes` (`lib/src/clones/clone_detector.dart`, `lib/src/clones/clone_runner.dart`): stop merging near-miss clusters transitively. Cap cluster diameter, require a minimum structural size (the `min-statements` filter does not exclude closing-brace-only spans), exclude doc-comment and brace-only spans in `block_extractor.dart`, and print the cluster id and a representative span. Also fix the `0 file(s)` summary, add `--no-log`, and downgrade intra-file one-line API call clusters to `info`.
5. For autofix, `fix` should refuse P1 and P2 shapes even when the user passes `--safety review`.
