# Dogfood 2: same 15 repos, current scanner, vs plans/scanner/DOGFOOD.md

Run 2026-12-01 (same day, later). Raw JSON/timings: `$SCRATCH/dog2/out/` (SCRATCH=/tmp/claude-0/-home-user-saropa-dart-utils/14bed94a-6c3c-51de-8f07-b9a85b4a63ba/scratchpad).
Labels (60 rows) below are mine, read from source; no second reviewer.

## Setup
- Snapshot: `git rev-parse HEAD` at start = `560006a81c5254adbcf470ba655c7d0e1556795b` PLUS the uncommitted working-tree edits of the other agent
  (7 files: pipeline.dart, wow/precommit.dart, lib_resolve.dart, tests...). HEAD moved to `66a0975` (triage commit) while I ran; the binary is the 560006a+dirty snapshot.
- `saropa_scan --version` = `saropa_scan 0.1.0`; built with `dart compile exe` from a copy of `tool/scanner` (lib symlinked). Util index embedded (1102 members, util 2.0.0).
- Each repo copied (tar, no .git) to `$SCRATCH/dog2/work`, deleted after. `nice -n 10`, `--jobs 1`, one repo at a time. `/usr/bin/time` is absent, so a python
  wrapper takes wall time and peak RSS (ru_maxrss of children). Commands: `scan --all --format json --no-log`, `scan --repeated`, `libmatch` (default and `--preset loose --include-unproven`), `dupes --preset balanced`.
- Mode (a) no `pub get` on all 15. Mode (b) `dart pub get` on 3 pure-Dart roots (flutter SDK absent, so Flutter repos and multi-package workspaces cannot be resolved): cfug/dio (root), felangel/bloc `packages/bloc`, dart-lang/core `pkgs/collection`.
- kLOC are copied from DOGFOOD.md (non-generated .dart) so rates compare.

## Per repo (mode a). scan = `--all` findings, ">=.5" = default tier (old value in brackets), hid = type-ambiguous findings hidden in the default view
| repo | kLOC | scan all | >=.5 (old) | per kLOC | hid | libmatch def/loose | dupes findings/clusters (old findings) |
|---|---|---|---|---|---|---|---|
| gallery | 85 | 24 | 18 (21) | 0.21 | 2 | 0/0 | 6/2 (124) |
| samples | 159 | 20 | 8 (8) | 0.05 | 1 | 0/1 | 10/5 (1592) |
| wger | 142 | 311 | 158 (176) | 1.11 | 13 | 0/7 | 6/3 (167) |
| smooth-app | 139 | 171 | 64 (67) | 0.46 | 26 | 0/6 | 15/7 (186) |
| aves | 114 | 281 | 155 (194) | 1.36 | 37 | 0/1 | 52/23 (CRASH) |
| zulip | 181 | 163 | 53 (57) | 0.29 | 4 | 0/0 | 4/2 (97) |
| Butterfly | 112 | 368 | 157 (261) | 1.40 | 86 | 1/1 | 28/14 (353) |
| immich | 96 | 180 | 60 (94) | 0.62 | 39 | 0/1 | 18/6 (476) |
| AppFlowy | 306 | 388 | 157 (199) | 0.51 | 63 | 2/8 | 145/63 (1422) |
| rustdesk | 85 | 230 | 99 (130) | 1.16 | 17 | 1/2 | 78/32 (CRASH) |
| dio | 23 | 42 | 21 (22) | 0.91 | 3 | 0/0 | 2/1 (30) |
| riverpod | 166 | 73 | 25 (25) | 0.15 | 2 | 5/5 | 14/6 (517) |
| bloc | 45 | 32 | 16 (19) | 0.36 | 2 | 1/1 | 8/4 (35) |
| core | 93 | 91 | 59 (59) | 0.63 | 1 | 0/1 | 44/20 (189) |
| http | 127 | 51 | 23 (25) | 0.18 | 5 | 0/0 | 63/17 (961) |
| **total** | 1873 | **2425 (2493)** | **1073 (1357)** | 0.57 (0.72) | 301 | **10 / 34** (8 / 33) | **493 / 205** (6149 / 1394) |

Cost (sum over 15 repos, load from other agents inflated some): scan 165 s incl. outliers (gallery 30 s and riverpod 40 s were contention, normally 3-12 s), libmatch 52 s, dupes 44 s.
Peak RSS: scan 293 MB (zulip), libmatch 151 MB, dupes 243 MB (gallery). Memory/time still a non-issue.

## Headline numbers
- Default tier: 1073 findings, 0.57/kLOC (was 1357, 0.72): -21%. With `--all`: 2425 (was 2493). 135 distinct rules fire (was 116); 116 reach >=0.5, 27 reach 10+ hits (was 35).
  The -284 in the default tier is mostly demotion: `list.orDefault` 92 -> 1 at >=.5 (73 more sit at 0.17-0.35), `double.isCloseTo` 30 -> 0 (36 at 0.15-0.45), `list.isNotListNullOrEmpty` 0 at >=.5 (103 at 0.3-0.4).
- **Crashes fixed**: `dupes` exits 1 (findings present, no error) on all 15 repos including aves (52 findings/23 clusters) and rustdesk (78/32). No stderr errors, no timeouts. libmatch/scan likewise.
- **dupes noise**: 6149 findings/1394 clusters -> 493/205 (-92% / -85%). Regex check of all 493: 0 in generated/bindings, 0 in i18n/website, 0 in test/example dirs.
  All clusters: 168 are 2-occurrence, 104 statement blocks, 72 whole functions, 29 expression fragments.
- Auto-resolve (text footer, default mode, no pub get): 81 confirmed, 110 dropped as wrong receiver type (these were FPs before), 252 left unresolved (confidence lowered, fixes `review`).
  The 301 hidden type-ambiguous findings are about the same set as the 252 unresolved plus low-scoring typed-ambiguous ones. Hidden = 12% of all findings.
- libmatch: default preset 10 findings (9 exact, 1 near; 7 >=.5), loose+unproven 34 (13 exact, 21 near; 9 are in test/example/tool paths). Roughly the same as before (8/33).
- Mode (b): `pub get` changed nothing in the default scan on all 3 repos (identical findings and confidences, a vs b). With explicit `--resolve`: dio 16 -> 17 confirmed, unresolved 4 -> 3;
  collection 28 confirmed both ways, 2 unresolved both ways, `--resolve` itself moves one finding (17 -> 18 at >=.5, total 31 -> 30); bloc 0 findings. So the `--resolve` upside from package types is ~1 finding per repo on these.
  Flutter apps cannot be pub-get'ed here, so the 252 unresolved there are unmeasured (Butterfly 74, AppFlowy 58, immich 38, aves 32 are the big ones; `Could not resolve ... Missing` warnings point at freezed/generated types).
- Recall loss from hiding: no rule that fired often before is now at zero in `--all`. At >=0.5 three families vanished: `list.orDefault`/`nullIfEmpty` on Strings (all FPs before), `isNotListNullOrEmpty` (deprecated family, FPs on Strings/Maps),
  `isCloseTo` (threshold FPs). Cannot say how many hidden items are real: of the 3 repos that resolve, only 1 of 6 unresolved items was recovered by pub get, i.e. hidden-only-because-unresolved is likely small (<~5% of the 301) for pure-Dart code, unknown for apps.

## Precision (fresh sample of 60, seed 20261201, my labels)
Catalog >=0.5 (30: 15 one-per-rule from the 40 most common rules + 15 uniform random): **28 TP / 2 unsure / 0 FP = 93% TP (100% non-FP)** (was 82% stratified, 69% random). Stratified half 14/15, random half 14/15.
- Unsure: Gallery expanding_bottom_sheet.dart:462 (`clamp(360, w).toDouble()` -> forceBetween, no gain), Butterfly timeline.dart:228 (`x < 0 || x > w || ...` partial chain, isNotBetween replaces only part).
- Spot TPs: wger log.dart:239 isNotNullOrZero; AppFlowy appflowy_cloud_urls_bloc.dart:138 removeLastChar; zulip model.dart:798 and internal_link.dart:350 `map.invert` on generated enum map;
  immich folder.service.dart:41 ensureKey; Butterfly sync.dart:662 sumBy; aves metadata_dir.dart:25 filterKeys; aves states_page.dart:71 `byPin[false] ?? []` orEmpty (Map value, correctly a List).
- Wrong-type check: ~20 of the 30 use ambiguous receivers (orEmpty, map.*, string.*, iterable.*); 0 had the wrong receiver type. Caveat: most hits are still one-token swaps (`.sum` -> sumBy, `Uint8List.fromList(e)`, `?? []`), real but low value.
- No finding in the sample was labelled "promoted by resolve": JSON carries no flag, so I could not select them (resolve stats exist only in the text footer).

libmatch loose (15 of 34): **5 TP / 1 unsure / 9 FP = 33%**. Exact tier 4 TP / 1 unsure / 1 FP of 6; near tier 1 TP / 0 / 8 FP of 9 (was exact 11/11, near 2/22).
- exact TP: bloc cache.dart:18 tryCast, riverpod render.dart:90 firstWhereOrElse loop, AppFlowy appflowy_date_picker_base.dart:182 startOfDay, smooth user_preferences_test.dart:162 (test code).
  exact unsure: core functions.dart:40 `Map.of(m)` -> shallowCopyMap (trivial). exact FP: riverpod object_extensions.dart:6 is the helper `cast<T>()` itself (self-definition not dropped).
- near FP: AppFlowy af_dropdown_menu.dart:443 (where+contains vs intersection), samples ci_with_channel.dart:68 (split/trim/where vs trimLines), rustdesk dialog.dart:2302 (RegExp vs extractFirstCodeBlock),
  smooth newsfeed_json.dart:557 (Map.map vs aggregateByKeys), wger error_dialogs.dart:119 (join vs buildQueryString), wger date.dart:46 (utc days vs dayOfYear), wger health_importer.dart:450 (not a `contains` difference), AppFlowy date_picker_test.dart:452.
  near TP: smooth new_product_footer_settings.dart:612 (where !contains = difference).

dupes balanced (15 clusters, first occurrence each): **7 TP / 5 unsure / 3 FP = 47% TP, 80% non-FP** (was 10%).
- TP: aves places_page.dart:60 `_groupToSections` copied in 3 pages; rustdesk view_camera_page.dart:629 `_buildCrossScrollbarFromLayout` copied from remote_page; rustdesk remote_tab_page.dart:431 args parsing x7/5 files;
  AppFlowy inline_actions_handler.dart:437, mobile_inline_actions_handler.dart:90, simple_table_more_action_popup.dart:144, rustdesk connection_page.dart:270 (near copies across desktop/mobile).
- unsure: Butterfly grid.dart:84 (CheckboxListTile), http redirect_tests.dart:339 (18x test body), core atsp.dart:59, core percent/decoder.dart:67, aves entry_viewer_stack.dart:994.
- FP: gallery cupertino_alert_demo.dart:39 (registerForRestoration lists), AppFlowy mobile_grid_summary_cell.dart:56 (widget tree), aves convert_entry_dialog.dart:115 (`dispose()` boilerplate).
- Remaining dupes noise: `sharedBlock(dynamic json)`-style signatures, widget-tree expressions (29 expression clusters), `dispose`/`registerForRestoration` boilerplate, and `lib/` conformance-test bodies (http).

## Regressions and new FP patterns
1. libmatch self-definition: riverpod `cast<T>()` still proposed as tryCast of itself; `dropSelfDefinitions` only guards same-named members. (also `lib.caching.memoize1` on a test util.)
2. libmatch near tier is still ~10% precise and 21 of 34 loose findings; not shown by default (only 1 near in the default 10), good, but `--preset loose` is unusable without a name-overlap gate.
3. `scan --all` JSON hides state: `hiddenTypeAmbiguous` is always 0 with `--all` (hidden list is empty), and resolve counts (confirmed/dropped/unresolved) appear only in the text footer. Tools cannot compute hidden/unresolved from JSON.
4. dupes flags do not do what help says: `--include-tests` and `--low-priority normal` leave findings unchanged (core 44/20, http 63/17 in all combos); the documented `--no-noise-filter`/`--include-generated`/`--why-filtered` (clones/WIRING.md) do not exist in the CLI. The "before filters" cluster count therefore cannot be reproduced, only compared against DOGFOOD.md (1394 -> 205).
5. Snapshot printed `DBG f=... recv=...` lines to stderr (1595 lines on the scan runs); not present in HEAD `lib/` now, but it floods logs if the build you ship has it. Also thousands of `warning: Could not resolve ...` lines (Butterfly) when generated files are missing.
6. Partial-chain isBetween/isNotBetween (Butterfly timeline.dart:228) and `startOfDay` replacing `DateTime(y,m,d)` (drops the UTC-ness difference) are still lossy; `string.nullIfEmpty` suggestions still trim by default.
7. Old FP patterns confirmed gone from the >=0.5 tier: String `list.orDefault`/`orEmpty` (110 dropped by resolve + 72 at 0.35), generated/docs/test dupes, `isCloseTo` thresholds. Not yet checked: behaviour-changing `average`/`add(Duration)` suggestions (not in my sample).

## What improved / what did not
- Improved: catalog precision (69% random -> 93% on 30), dupes precision (10% -> 47%, noise -92%), both dupes crashes fixed, wrong-receiver FPs eliminated at >=.5, per-kLOC rate honest (0.57).
- Not improved: libmatch is still nearly silent on apps (10 in 1.87M LOC) and its near tier is noise; recall is ~0.5/kLOC of mostly trivial swaps; Flutter apps remain unresolvable without the Flutter SDK, so 252 findings sit unresolved.
- Caveat: 60 labels by one reader; exact sample sizes give roughly +-12 points at 95% for the catalog tier; compare trends, not decimals.

## Recommendations
1. Export `resolve {confirmed,dropped,unresolved}` and a per-finding `resolved:true|false` into JSON so hidden/unresolved is measurable; make `hiddenTypeAmbiguous` independent of `--all`.
2. Wire `--include-generated`, `--no-noise-filter`, `--why-filtered` and make `--include-tests` work for dupes, or remove them from the docs.
3. libmatch: extend self-definition drop to "the finding replaces the body of an extension member that has the util's shape", and require name/identifier overlap for the near tier (or hide it even in `loose`).
4. Dupes: drop clusters whose parameters are all `dynamic`, expression-kind clusters of widget constructors, and `dispose`/`registerForRestoration`-style lists; keep function and >=3-file statement clusters.
5. Teach resolve a Flutter-less fallback (stub Flutter/freezed types) or document that Flutter apps need `flutter pub get`; re-run Butterfly/aves/immich with a Flutter SDK to measure the real recall loss of the 252 unresolved.
6. Re-check the behaviour-changing suggestions (`average`, `add(Duration)`, `startOfDay` on UTC) with a labelled sample before treating 93% as the final precision.

## Fixed after this run
- dupes `--include-tests` and `--low-priority normal` now lift BOTH the CLI exclude set and the noise filter's low-priority path filter (`excludeLowPriority: false`); test: a duplicate only in `test/` is reported with either flag, not by default.
- Added `--no-noise-filter`, `--include-generated`, `--why-filtered` to `dupes` (text: per-reason counts on stderr; json: top-level `noise` object from `CloneRunStats.noise`).
- JSON (`scan`, `dupes`, `libmatch`) carries `summary.resolve {confirmed, dropped, unresolved, hiddenTypeAmbiguous}` and `summary.libmatch {exact, near, dropped}`; the text footer reads the same counts. `hiddenTypeAmbiguous` is 0 with `--all` (nothing is hidden), by design.
- libmatch skips an extension member whose whole body is the matched util (own helper, riverpod `cast<T>`), an enclosing member with the util's name, and files under `lib/` of a package that defines the matched member.
- libmatch near tier: default view shows exact/literal copies plus near copies with similarity >= 0.95; the rest are held back and counted ("N near matches hidden: use --preset loose"; shown by `--preset loose` / `--include-unproven`). Injected-corpus recall (bench/bin/score_lib.dart, libmatch): exact-tier unchanged (same results with `--include-unproven` before and after: 42% member-correct, 10 near); default view 38% -> 35% only because 4 near copies are now hidden; decoy precision 99% -> 100%.
- No `DBG` output in lib/ or bin/; test asserts a default scan's stderr has no `DBG` and no JSONL lines.
- Also: 4 MiB `--max-file-bytes` cap applied to dupes / scan --repeated / ulf index ("skipped: too large"); libmatch fix imports are filtered through `isAllowedImportUri`.
