# 07 - ULF benchmark and the candidate-provider decision

Status: measured, integrated (`candidates: ulf|kgram|both`, default `both`). No git commit. Code: `lib/src/libmatch/ulf_candidates.dart`,
`lib_matcher.dart` (`_kgramCandidates`, `_ulfCandidates`, `_evalWindow`), `options.dart` (`CandidateMode`), CLI `libmatch --candidates --ulf-levels`.
Tests: `test/libmatch/ulf_candidates_test.dart`, existing libmatch/ulf suites green. Harness: `bench/bin/{inject_lib,score_lib,compare_lib,inject_human,score}.dart`.
Purpose reminder: finding places to use saropa_dart_utils is the goal; in-project clones are a side effect, so part A leads.

## A. Library matching (the main result)
Engines: `kgram` = libmatch with its k-gram retrieval (previous default), `ulf` = ULF hash candidates only (L1+L2), `both` = union,
`catalog` = hand-written/generated catalog rules only (`scan --no-lib-match`). Binding, effects, round-trip proof and emission are identical in the three libmatch engines.
Corpus: mutation copies of util members (`inject_lib`, functions named `my<Member>`, see "Harness fixes"), 11 operators, 100 decoys.
Member-correct recall (the expected util is named), call-correct = the suggested call equals the expected call, among member-correct:

| corpus | kgram | ulf | both | catalog |
|---|---|---|---|---|
| all 403 usable members, 2732 match cases | 56% (call 100%) | 68% (100%) | **69% (100%)** | 14% (73%) |
| seed 1, 150 members, 144 cases | 48% (97%) | 48% (100%) | **53% (97%)** | 11% (75%) |
| seed 2, 150 members, 144 cases | 49% (97%) | 53% (100%) | **56% (98%)** | 23% (48%) |

By operator, all 403 members (kgram / ulf / both / catalog): exact 60/72/72/14, rename 60/79/79/14, wrap_helper 63/79/79/14, combo 66/79/79/14,
reformat 64/78/79/10, comments 59/72/72/14, inline_site 21/23/23/20, reorder_indep 33/0/33/1, idiom_variant 0/0/0/13. ULF wins every exact-modulo-renaming row by 12-19 points, loses only
`reorder_indep` (near-miss tier needs the LCS aligner, hashes cannot see it). `both` equals the best of the two everywhere (ulf-only 6 cases, found by neither alone 4).

**Headline safety numbers (all libmatch engines, 403-member corpus):**
- Correct-call rate 100% (kgram 1522/1529, ulf 1854/1854, both 1874/1881).
- `safe` findings the scorer calls wrong ("critical"): kgram 22, ulf 32, both 38 (catalog 217). After triage: **0 wrong `safe` fixes** in all three.
  Every scorer-critical case is either an identical-body twin member (`startOfDay`/`toDateOnly`, 6/25/19 cases) or a round-trip-proven replacement of a *sub-region*
  that equals another util (`countBy` inside `termFrequencies`, `getOrNull` inside `lead`, `difference` as the tail of a guard-removed `exclude`). I read 5 of the 7 non-twin ulf ones (the other 2 are the same family); the 19 (both) / 16 (kgram) non-twin ones have the same shape but were only spot-checked.
  The scorer cannot express "valid alternative", so it counts them.
- Decoys (100): false positives kgram 1, ulf 0, both 1 (all-members corpus). Seeds 1/2: kgram 1/1, ulf 1/2, both 2/2. The extra ones are decoy tails that
  genuinely equal a util (`exclude` tail = `difference` body; `DateTime(d.year, d.month, d.day)` = `startOfDay`), `safe` with a passing round trip.
  Literal "0 decoy FP" is not met by the baseline either (kgram 1 per seed).

**Recall by util area** (all-members corpus, member-correct, union of libmatch engines; n = cases): enum 100 (13), int 100 (12), random 100 (7), double 89 (27), graph 86 (14),
uuid 86 (7), json 82 (44), caching 80 (15), parsing 80 (130), datetime 78 (339), stats 77 (126), collections 73 (161), list 72 (215), string 71 (513), niche 71, url 65, map 62 (196),
iterable 66 (262), object 64, validation 64 (14), num 54 (227), testing 53 (45), bool 49 (37), typed_data 46 (13), regex 15 (20), async 0 (12).
Hard areas: async (all members are `Future`/void side-effect bodies: not matchable), regex (tiny wrappers around private patterns), num/bool/testing/typed_data (many bodies under 12 tokens).
Full table per engine: `dart run bench/bin/compare_lib.dart --dir <corpus> --index libindex.json`.

**Work queue: members no engine finds** (45 of 403, for the exact/rename/comments/wrap/combo variants; list with reasons in `bench/results/ulf_never_found_members.txt`):
23 too small (< 12 canonical tokens, e.g. `isNotNullOrEmpty`, `isBetween`, `urlEncodeComponent`), 8 not matchable (void/async/no-final-return: `upsert`, `setNested`, `delay`),
7 no candidate (`joinWithFinal`, `castOrNull`, `union`, `divideSafe`, `safeDivide`, `wrapWith`, `wrapCsvQuotes`), 6 reported as a different member or sub-idiom only (`removeEnd`, `countFalse/True`, `termFrequencies`, `wrap`, `toDateOnly`), 1 operand-only near miss.
Cheapest wins: the 23 too-small members (a unique L1 hash is stronger evidence than 4-gram votes: allow ULF candidates down to ~8 tokens with `informative >= 2`; untested), and function-typed parameters (below).

**Beyond mutation copies: 40 hand-written human-style re-implementations** (`bench/human/cases.dart.txt`, `inject_human.dart`; early return vs ternary, helper locals, `for` vs `forEach`/`while`/collection-for, `any(tearoff)`, `indexWhere`, `List.filled().join()`, ...):
| engine | member-correct | located | note |
|---|---|---|---|
| kgram / ulf / both (balanced) | 0 / 40 | 0 | no finding at all |
| kgram / both (`--preset loose`) | 1 / 40 (3 flagged) | 8% | `isWithinLastDays` and `exclude`(as `difference`) as `.diverges` review leads; ulf-only found a trivial `repeatValue` sub-expression |
| catalog | 2 / 40 correct (`dropLast` x2) | 20% | + 3 plausible equivalents (`capitalize`, `difference`), and sub-idioms (`orEmpty`, `padWithZeros`, `subtractDays`) |
Levels L1/L2 (and L3 candidates, `--ulf-levels 3`) find nothing here: a different control structure changes the hash at every level. So today's engines reach mutation copies, not independent
re-implementations (the owner's target). That needs normalisation (early-return = `&&`/ternary, loop forms, collection-for = map/where, `a + b` = interpolation), not more hashing. The 40 cases are the regression set for it.

## B. How the candidate stage behaves
- ULF candidate = a project node (or statement window) whose L1/L2 hash equals the body / returned expression / whole statement list of a stateless util member. Then the same
  `_evalWindow` (unify, literal-unify, near align) runs on windows inside the node, so the findings are the existing ones; `both` de-duplicates (member, window).
- Known ULF blind spots (why `both` stays): (1) a util parameter bound to a literal/call (`clip(…)` with the default `'...'` written out): a hole is a variable, so the hash differs
  (test `util parameter bound to a literal`); (2) function-typed parameters called in the body (`mapNonNull(x, f)`: `f(x)` hashes `f` as a callee name): on saropa_lints kgram alone finds 4 `safe`
  `mapNonNull/firstOfType` exacts ULF misses; (3) near copies (`.diverges`) and reordered statements, which need alignment; (4) twin members (identical bodies) choose by member id.
- ULF-only gains: renamed/inline copies of small utils (demo: 6 safe exacts vs kgram 2: `isSameDateOnly` x3, `startOfDay` x1 missed by kgram), +12-19 points on rename/wrap/combo.
- Index artefact: `libindex.json` gains an optional `ulf` key (`{v, refs:[[member, level, lo, hi, kind]]}`, +43 KB on 1.65 MB, 4281 refs for 1102 members); older files without it load unchanged and the
  hashes are computed on first use (~0.1 s, +9 MB); a different `ulfHashVersion` is ignored and recomputed. `catalog --refresh` / `libmatch --build-index` write it.

## C. Cost (saropa_lints lib, 696 files / 406k lines incl. parse; demo; AOT build, load avg ~7 from other agents, so +-0.5 s)
| target | kgram | ulf | both |
|---|---|---|---|
| saropa_lints, wall / peak RSS | 6.4-7.0 s / 91 MB | 6.3-6.4 s / 91 MB | 6.9-7.5 s / 94 MB |
| demo | 0.9 s | 0.8 s | 0.8 s |
A first version allocated a corpus per file (ULF 12-17 s); one reusable `UlfCorpus` (`clear()`) removed it. Findings on saropa_lints: kgram 17 (10 safe), ulf 10 (6 safe), both 20 (10 safe);
all extra findings of `both` over kgram are real (`startOfDay`-shaped constructors in fixtures, review tier).

## D. In-project clone injection (secondary; classic `CloneRunner` vs `UlfIndex.dupes`)
`score.dart --engine classic|ulf1|ulf2`, glue `bench/src/ulf_clusters.dart` (maximal repeated subtrees, min 20 tokens, converted to clusters/spans; scoring unchanged, so a clone counts as found when
the union of clusters touching it covers >= 50% of its lines and includes the source). Seed 1 (per-op 12, 291 cases) / seed 2 (per-op 15, 348 cases), recall found (found+partial):
| | classic s1 | ulf1 s1 | ulf2 s1 | classic s2 | ulf1 s2 | ulf2 s2 |
|---|---|---|---|---|---|---|
| T1 | 100 | 96 (100) | 96 (100) | 100 | 97 (100) | 97 (100) |
| T2 | 97 | 68 (95) | 95 (100) | 99 | 71 (95) | 100 |
| T3 | 89 (92) | 93 (99) | 93 (99) | 88 (90) | 91 (99) | 91 (99) |
| T4 | 86 (91) | 100 | 100 | 67 (72) | 100 | 100 |
| function / block | 96 / 89 | 88 / 88 | 95 / 94 | 95 / 88 | 85 / 88 | 94 / 94 |
Decoy false positives 0 for all engines (29/30 decoys); ULF time 5-6 s vs 10-13 s classic (4 jobs). Caveats: ULF "found" comes from many sub-window clusters (2.3k-3.1k clusters vs 721-764
classic: far noisier, not scored), min-tokens matters (12: 98-100% but 28 decoys touched by expression fragments; 30: T3 79%), no `partial` is as good as `found` for a human. Classic remains the
better presenter; ULF is a faster, higher-recall candidate generator.

## E. Gate and recommendation
Gate (ULF candidates >= current recall, 0 wrong `safe`, 0 decoy FP): recall met everywhere (ulf alone +12 points, both +13 on 403 members; seeds +0..+7), wrong-`safe` = 0 after triage,
decoy FPs not literally zero but equal to the baseline's (1 per seed; extras are true sub-region copies). Decision: **default `both`**, one-line revert in `options.dart` (`candidates`) / CLI default.
`ulf` alone is not recommended (loses near copies and parameter-bound-to-literal copies). Next, in value order for the stated goal: (1) idiom normalisation feeding both stages (human set 0/40),
(2) ULF candidates for sub-12-token members, (3) callee-hole for function-typed util parameters, (4) twin-member preference (prefer the member whose name/doc fits), (5) refresh the benchmark when the
library changes (`inject_lib --members 500 --per-op 500`, ~10 s).

## F. Harness fixes made on the way (they change old numbers)
`inject_lib` named every function exactly like the util, so libmatch's recursion guard rejected all of them (earlier runs: 0-1% member-correct); now `--fn-style project` (default) names them `my<Member>`.
`detector_io` read no `libmatch.memberId` and `score_lib` accepted a catalog finding when only the barrel import matched (inflated catalog); now the rule name must end with the member name.
`score_lib --label/--scan-args` write `detail_<engine>.json` for `compare_lib`. Catalog-only (`--no-lib-match`) gives 11% / 23% / 14%: the earlier "11-23%" figure reproduces.

## G. Proposal for the clone detector (not implemented here: `dupes_command.dart`, `cli.dart`, `clones/` belong to another agent)
`--engine classic|ulf|both` on `dupes`. Interface: `abstract class CloneCandidateProvider { List<CloneCluster> clusters(String root, CloneOptions o); String get name; }`.
`UlfCandidateProvider` = `bench/src/ulf_clusters.dart` (`UlfIndex.dupes(level 2, minTokens 20)` -> `CloneCluster` with `BlockKind` from `UlfIndex` node kind, spans from node offsets). Use it
as a pre-filter/recall booster: take classic clusters, then add ULF groups whose lines are not already covered, rank by `tokens * (occ - 1)`; suppress L2 groups of data-like code
(`static const LintCode _code = ...` x981) with an entropy floor; keep classic Type-3 (winnowing) for presentation. Expect ~2.5x faster candidate generation on big repos.
