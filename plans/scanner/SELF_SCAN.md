# Scanner self-scan (dogfood) - saropa_scan on saropa_dart_utils `lib/` and on its own `tool/scanner/lib`

Run 2026-12-01 on a private snapshot (exe built from a copy of `tool/scanner` at 15:28; the repo scanner has been edited since). Targets were copied to scratch so no `.saropa_scan/` was written to the repo. All runs `-j 1`, `nice -n 10`, `--no-cache`. TypeScript `extension/src` skipped; `tool/scanner/demo` not scanned.
Raw outputs: `$SCRATCH/sd/*.json` (scratchpad `.../scratchpad/sd/`). Counts below are from those files.

## 1. Headline numbers

| Run | Files | Findings | Wall | Peak RSS |
|---|---|---|---|---|
| build exe (`dart compile exe`) | - | - | 36 s | - |
| `dupes --preset balanced` on `lib/` | 479 | 113 (33 clusters; 93 dup / 20 near-dup) | 1.0 s | 84 MB |
| `libmatch` on `lib/` (`--explain`) | 479 | 12 hits (7 safe, 5 "diverges"), 409 candidates rejected | 6.0 s | 95 MB |
| `scan --all` on `lib/` | 479 | 307 (156 files, 296 fixable, all `info`) | 0.6 s | 67 MB |
| `scan --all` on `tool/scanner/lib` | 184 | 303 (105 files) | 3.0 s | 75 MB |
| `dupes --preset balanced` on scanner | 184 | 285 findings / 75 clusters (283 are 1-3 line expressions) | 1.6 s | 124 MB |
| `libmatch` on scanner | 184 | 4 (1 safe, 3 diverges) | ~2 s | n/a |
| `stats` / `heatmap` / `helpers` / `doctor` / `search` | 663 | - | 4.0 / 0.5 / 0.4 / 0.2 / 0.2 s | 89 / 74 / 68 / 2 / 2 MB |

`stats`: adoption 65.6% (1164 adopted, 610 replaceable = 307 + 303, consistent with `scan`). Heatmap: 663 files, 83,474 LOC. One unexplained outlier: a `scan --all .` over the same 663 files took 348 s once while the machine was at load 7 on 4 cores; the rerun took 4.5 s. Not reproduced, so treat it as contention, but keep an eye on it.

## 2. (a) Util-library internals: clusters worth consolidating (`dupes`, `lib/`)

Never change public signatures. "Helper" means a private function, or a non-barrel internal file; the public members become one-line wrappers.

| # | Location (lib/) | Size x occ | Proposed shared helper | Risk |
|---|---|---|---|---|
| C1 | `int/int_iterable_extensions.dart:15-82`, `double/double_iterable_extensions.dart:46-110`, `iterable/iterable_extensions.dart:26-90`, `enum/enum_iterable_extensions.dart:17-35` (clone-001/002/006/008/009/012) | ~30 lines x 8 bodies (most/least x int/double/generic/enum) | one private `_extremeOccurrence<T>(Iterable<T>, {required bool most})` next to `Occurrence`; public `mostOccurrences`/`leastOccurrences` stay as wrappers | Low-Med: tie-breaking is HashMap-order dependent today (tests only assert "one of"); keep strict `>`/`<`. Fixes BUG-004 once for all |
| C2 | `async/stream_buffer_utils.dart:8-37` == `async/stream_window_utils.dart:8-37` (clone-003, 100%) | 30 lines x 2 | `windowCount` delegates to `bufferCount` (or the reverse); optionally `@Deprecated('alias')` one name, never remove | Low |
| C3 | `string/apply_patch_utils.dart:110-142` (`_splitLines` / `_opToLines`, clone-010) | 15 lines x 2, identical | delete `_opToLines`, call `_splitLines` | None (both private) |
| C4 | `collections/hyperloglog_utils.dart:204-215` and `parsing/stable_hash_utils.dart:140-153` (`_mul3232`, clone-015) | 14 lines x 2 | single internal 64-bit-limb math file (not in the barrel, `@internal`) | Low; keep the web-exactness comment |
| C5 | `num/num_prime_utils.dart:19` (`_isqrt`) == public `num/num_more_extensions.dart:170 isqrt` (libmatch) | 10 lines x 2 | `num_prime_utils` calls public `isqrt`; hoist out of the `primeFactors` loop condition | Low; fixes BUG-005 once |
| C6 | `iterable/iterable_more_extensions.dart:124-154` (`argMinBy`/`argMaxBy`, clone-014) | 14 lines x 2 | private `_argBy(keyOf, int sign)` | Low |
| C7 | `async/throttle_utils.dart:18-57` (`throttle` vs `throttleCancelable`, clone-020) | 15 lines x 2 | `throttle` built on `throttleCancelable(...)` internals | Med: public doc promises non-cancellable; verify timer ownership |
| C8 | `graph/dijkstra_utils.dart:29-43` vs `:63-76` (clone-005) and `int_iterable_extensions.dart:54-81` | 14 lines x 2 | private relax-edge helper | Low |
| C9 | `map/map_nested_extensions.dart:26-42` vs `parsing/nested_query_parser_utils.dart:20-38` (clone-004, 97%) | 17 lines x 2 | shared private nested-key walker; needs a human look (tier=suppress) | Med |
| C10 | `fold<double>(0, (s, v) => s + v.toDouble())` x8 in 6 files (clone-007/011: `collections/sliding_window_aggregate_utils`, `num/num_stats_utils`, `stats/*`) | 1 line x 8 | own `NumIterableSumExtensions.sum` (scan also flags `stats/metric_rollup_utils.dart:13`) or one `_sumAsDouble` | Low |
| C11 | `DateTime(d.year, d.month, d.day)` x17 files in `datetime/` (clone-016/018/022 + `scan` rule `DateTimeBoundsExtensions.startOfDay`, 17 hits) | 1 line x 17 | use own `.startOfDay` (same expression, same local-time result) | Low. Not a bug, but the dartdoc of `startOfDay` should say it drops UTC-ness (tests assert `isUtc == false`) |
| C12 | `.toString().padLeft(2, '0')` x11 (`date_format_preset_utils.dart:79 _pad2`, `date_time_calendar_extensions.dart:123-139`, `duration_clock_format_extensions.dart:54`) | 1 line x 11 | own `padWithZeros` | Low |
| C13 | `ArgumentError('low ($low) must be <= high ($high)')` x4, `RangeError('index ...')` x3 (`fenwick_tree_utils`, `interval_tree_utils`, `data_binning_utils`) | 1 line | own `guardArgument` (scan: 4 hits) | Low |
| C14 | `a.length < b.length ? a.length : b.length` x4 (`list_string_extensions`, `semver_utils`, `hierarchical_cluster_utils`) | 1 line | `dart:math min` | None |

Alias/guard patterns the clone engine cannot see (below its size floor): `string/string_lower_extensions.dart:15` `padLeftTo(...) => padLeft(...)` (pure alias of the SDK method, and the file comment says a previous alias collided, BUG-002 in code comments); `iterable_nullable` guards (`this?.isEmpty ?? true` and `this?.isNotEmpty ?? false` re-spelled in `list_nullable_extensions.dart:26,49`, `scan` hits for `isListNullOrEmpty` x3 / `isNotListNullOrEmpty` x4); `result.isEmpty ? null : result` x13 (`nullIfEmpty`, 4 of them are Set/List receivers, see scanner bug S1); `?? ''` x25 (`orEmpty`, conf 0.4 so low value).

## 3. (b) lib/ hand-reimplementing its own utils (`libmatch`, own definitions excluded)

The tool rejected 322 candidates as "enclosing function has the util's name" (own definitions) plus 86 "differs only in operands"; the 12 hits that remain:

| Site | Reimplements | Verdict |
|---|---|---|
| `async/stream_buffer_utils.dart:11` and `async/stream_window_utils.dart:11` | each other (`windowCount` / `bufferCount`) | True duplicate (C2). Scanner trap: both fixes are "safe", applying both makes each delegate to the other = infinite recursion (S3) |
| `num/num_prime_utils.dart:20` | `isqrt` | True (C5, BUG-005) |
| `html/html_utils.dart:247` `toPlainText` | `NullableWhen.mapNonNull` | True: `removeHtmlTags(t).mapNonNull(unescape)` |
| `string/text_similarity_utils.dart:9` `termFrequencies` | `IterableCountBy.countBy` | True: `tokens.countBy()` |
| `parsing/ini_parser_utils.dart:68` `parseEnv` flatten loop | `MapMergeListExtensions.mergeAll` | True: `sections.values.mergeAll()` |
| `graph/hierarchy_utils.dart:31` `flattenHierarchy` map literal | `hierarchyFromParentIds` | True; same-file, public sibling |
| `datetime/date_time_relative_predicate_format.dart:128` | `calculateAgeFromDate` (88%, "diverges") | Real near-copy: `years` loop == `fromDate.calculateAgeFromDate(toDate)`; the "lacks `return _`" note is noise |
| `list/list_string_extensions.dart:198` | `isContainedInAny` (94%) | False positive: receiver direction is reversed on purpose (`anyContains`) |
| `parsing/accept_language_utils.dart:57`, `string/string_more_extensions.dart:14`, `string/text_fingerprint_utils.dart:22` | `stableSort`, `removeWrappingChar`, `tokenizeKeyphrases` | Different semantics (repeat strip, no stopwords, quality sort): "diverges" leads, not duplicates |

`scan --all` on lib/ (self-definitions removed by heuristic: 14 of 307) adds ~290 raw-expression-vs-own-util sites; top: `isNotBetween` 31, `orEmpty` 25, `startOfDay` 17, `isBetween` 16, `removeAll` 16, `nullIfEmpty` 13, `padWithZeros` 11, `addDays` 10, `addNotNull` 9 (conf 0.3, low).

## 4. (c) Scanner internals (`tool/scanner/lib`), prioritised

| P | Cluster | Occurrences | Proposal |
|---|---|---|---|
| 1 | Two different `globToRegExp(String)`: `clones/clone_runner.dart:30` (naive regex, backtracking-prone, `**` without `/` differs) and `config.dart:231` (linear-time matcher). Same name, different semantics | 2 | delete the clone_runner copy, import `config.dart`'s; add a test that `dupes` excludes behave like `scan` excludes |
| 2 | "Is this dir the saropa_dart_utils package" re-spelled with 3 regex variants (`^name:\s*saropa_dart_utils` with and without `\s*$`): `catalog/util_version.dart:56` (`isUtilPackageDir`), `libmatch/runner.dart:58`, `cli.dart:648`, `commands/ulf_command.dart:192`, `commands/wow_verify.dart:21`, `verify/verify_catalog.dart:147` | 6 | everyone calls `isUtilPackageDir`; the variants disagree on trailing text (`name: saropa_dart_utils_extra` matches the loose ones) |
| 3 | `p.isAbsolute(x) ? x : p.join(root, x)` (+ `p.normalize`) | 5 + 3 (`cli.dart:270`, `wow_support:240`, `discovery:209`, `fix/journal:31`, `provenance/driver:112`) | one `resolveAgainst(root, path)` in a shared path module |
| 4 | `p.relative(t, from: root).replaceAll(r'\', '/')` / `p.posix.joinAll(p.split(...))` (rel-path normalisation) | 6 + 4 | one `relPosix(root, abs)` (also kills the `wow_helpers` 6-fold repeat) |
| 5 | `dir.listSync().whereType<File>().where(.json)` (+sorted) | 4 (`catalog.dart:118`, `embed_gen:10`, `diag_doctor:242`, `provenance/manifest:35`) | `listJsonFiles(dir)` |
| 6 | `installHook` / `installHookFile` bodies (`wow/precommit.dart:71-94`) | 2 x 9 lines | `installHook` delegates to `installHookFile` |
| 7 | `_cap(String)` capitalize in `clones/anti_unifier.dart:57` and `clones/au/proposer.dart:128`; a third `_cap` in `provenance/comments.dart:355` is a truncate with the same name | 3 | one `capitalize` (this is the only finding `helpers` reported) and rename the truncate to `_clip` |
| 8 | `x.length > 60 ? '${x.substring(0,57)}...' : x` truncation | 6 (`lib_matcher` x2, `util_index_builder`, `matcher` x2, `tests_delta/upstream`) | one `ellipsize(s, n)` |
| 9 | ArgParser option boilerplate: 9 `ArgParser()` sites, each repeating `--format/--no-log/--no-cache/--progress/-j/--exclude` (32 `'help'` checks); `dupes_command.dart:69-77` 8x | ~9 | `addCommonOptions(parser, {…})`; this is also where `libmatch` lost `--no-log` (S6) |
| 10 | JSON output: 58 `jsonEncode`/15 `JsonEncoder.withIndent` call sites across modules | 15 | `writeJson(sink, value)` helper; low value |

## 5. (d) Scanner bug reports (repro against the snapshot exe)

| ID | Repro (from a copy of lib/ with a renamed pubspec) | Observed / expected |
|---|---|---|
| S1 | `scan lib --all`, finding `string.nullIfEmpty` at `parsing/cron_utils.dart:158` (`values` is `Set<int>`), also `range_header_utils.dart:78` (`List`), `string_analysis_extensions.dart:213` (`List<String>`) | Suggests `values.nullIfEmpty(trimFirst: false)` (the String extension) on a Set/List: type-blind false positive. `why-not` then says "the rule does match ... which guard dropped it, if any", which is confusing for a reported finding |
| S2 | In the real repo: `saropa_scan libmatch lib` (project root = the util package) | `0 finding(s) in 0 file(s)`, exit 0, no hint. `runner.dart:90` silently excludes `lib/**` when `isUtilPackage(root)`. Should print "util package detected: lib/** excluded; use --include-self" (needed for this very exercise; I had to rename the pubspec) |
| S3 | `libmatch lib` hits 1+2 above; `fix --from-findings` | Both are `[fix:safe]` and point at each other. Applying both = mutual infinite recursion. The fixer needs a "target is itself being replaced" check |
| S4 | `explain lib/async/stream_buffer_utils.dart:11` (a libmatch hit), `explain lib/int/int_iterable_extensions.dart:17` (a dupes hit), `explain c_fziwenxy` / `explain clone-001` | "no rule matches here" / "Unknown rule or location": `explain` only knows catalog rules, not libmatch hits or clone clusters (stableId is printed in JSON but unusable). `why-not num.padWithZeros ...` -> `Unknown rule` (the id is `int.padWithZeros`; no did-you-mean) |
| S5 | `helpers` on `scan/` prints ``use `$0.capitalize()` `` (unsubstituted placeholder) and "11 use(s) cannot be redirected automatically" for 7 callers | Message template bug. It also missed private helper re-implementations in lib/ that `libmatch`/`scan` found (`_isqrt`, `_pad2`): helper detection looks at far fewer shapes than libmatch |
| S6 | `libmatch ... --no-log` -> `Could not find an option named "--no-log"` while `scan`/`dupes` accept it | Inconsistent CLI; libmatch `--help` also lacks `--format md/html` parity notes |
| S7 | `search trim and return null if empty` outside the util repo -> `CAPABILITIES.md not found. Pass --capabilities <file>.` exit 2 | The feature is useless in any consumer project without the flag; embed the capability text in the exe. Once supplied, the answer (`nullIfEmpty`) is right but rank 5 is a noise field (`ifEmpty (field)` in `url_template_utils`) |
| S8 | `doctor` | Says `scanner 0.2.0` while `--version` and JSON `toolVersion` say `0.1.0` (`cache.dart` `scannerVersion` vs `report.dart` `toolVersion`; head of repo appears already unified). Also `[ok] catalog ... disk: <exe-dir>/../assets/catalog [package assets] missing` (an invented path derived from the exe location, shown with an [ok] status) and `adoption of saropa_dart_utils: possible` printed under an SDK warning with no verb |
| S9 | `dupes` suggestions on lib/: names like `sharedBlock`, `sharedToDouble` for a `fold` expression, params typed `dynamic`; clone-001 suggestion body keeps `// ignore:` comments and `// TODO: return the computed value` | Cosmetic but it is the first thing a user reads; for `refused` tier clusters (most of them) a reason line would be more useful than a body |
| S10 | `libmatch` on `scan/lib/src/pipeline.dart:90` (`text.split(RegExp(r'\r?\n')).map(trim).where(isNotEmpty)`) | "Near copy of `tokenizeWords` (88%)... `tokenizeWords(text)` has the util behaviour": false positive that would change behaviour (words vs lines); similarity is token-shape only |
| S11 | `stats` | "Impact ... 43 lines, 313 decision points, ~625 min" next to 610 findings; and the adoption score treats the util library's own calls as "adopted" so lib/ scores 65.6% (not meaningful for the library itself) |
| S12 | `dupes lib --explain-pair=A:8,B:8` | Prints one token per line (163 lines) for a 30-line pair; a side-by-side diff or aligned ranges would be readable |

No crashes. No slow files (largest run 6 s). Memory stayed under 125 MB at `-j 1`.

## 6. Library bugs filed from this exercise (bugs/)

- `bugs/BUG-004-doubleIterable-mostOccurrences-nan-typeerror.md`: `<double>[nan].mostOccurrences()` throws `TypeError` (found via C1 clones). Same in `leastOccurrences` and the generic `Iterable<T>` versions.
- `bugs/BUG-005-isqrt-int64-overflow-isPrime-wrong.md`: `isqrt(maxInt)` is negative; `isPrime(maxInt)` is `true`, `primeFactors(maxInt)` is `[maxInt]` (found via the `_isqrt` libmatch hit).
- `plans/history/2026.12/2026.12.03/bug-006-flattenhierarchy-cycle-silent-drop.md`: cycle / self-parent nodes silently vanish; dartdoc says "unbounded recursion" (found via the `hierarchyFromParentIds` hit). **Fixed in `1c19dfc`.**
Numbers 002/003 were skipped on purpose: lib comments already cite BUG-002/003 for older, closed bugs (`string_lower_extensions.dart:10`, `string_extensions.dart:6`).

## 7. What the tool taught us

1. `dupes` is excellent at the "same body, five type variants" problem (C1 found four copies of the same latent NaN crash) and weak below ~3 lines: the real dog-food debt is in idioms (`DateTime(y,m,d)` x17, `padLeft(2,'0')` x11, `?? ''` x25) that only the catalog `scan` sees, and `scan` is type-blind (S1).
2. `libmatch` found real duplicates inside the library (7 true of 12) in 6 s, and its "diverges" tier is a lead generator, not a verdict (4 of 5 were intentional variants). Self-exclusion of the util package (S2) hides the best use case.
3. Two of three library bugs came from reading libmatch/dupes neighbours, not from the tool's headline output: duplicates are where one copy gets fixed and the other not (`isqrt`/`_isqrt`).
4. The scanner has the same disease the tool diagnoses: two `globToRegExp`, six "is this the util package" checks, rel-path normalisation x10. Priority 1-2 in section 4 are correctness risks (divergent exclude semantics), not tidy-ups.
5. Performance is a non-issue (whole lib in 1 s, <125 MB at `-j 1`), so `--preset balanced` could safely be the default and `loose` used in CI trend reports.
6. Fix automation needs a graph view (S3): proposals that replace a body with a call to another replaceable body must be checked for cycles.
