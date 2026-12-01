# 09 - Evaluating the clone detector (recall / precision)

Status: harness prototyped in `tool/scanner/bench/` (inject + score). Numbers below are from the
detector as of this writing; re-run to refresh. Companion: `plans/scanner/ARCHITECTURE.md`.

## 1. What we measure

| Metric | Definition | Source of truth |
|---|---|---|
| Recall by operator / type | injected pairs found / injected pairs, per mutation operator and per expected type T1..T4 | injection benchmark (automatic) |
| Recall by granularity | same, split `function` (whole function copied) vs `block` (10-statement run) | injection benchmark |
| Coverage | share of the injected lines covered by blocks of the matching cluster; `found` >= 50%, `partial` < 50% | injection benchmark |
| Misattribution | injected lines clustered, but never with their true source | injection benchmark |
| Decoy false-positive rate | decoys (10 statements stitched from unrelated functions) covered >= 50% by a function/statement block | injection benchmark |
| Raw precision | share of reported clusters whose members are genuine duplicates | labelled sample (section 4) |
| Actionable precision | share of reported clusters where a human would accept the suggested util (right parameters, worth extracting, not boilerplate, not generated, not intentionally duplicated) | labelled sample |
| Parameter fidelity | for accepted clusters, share whose inferred parameters need no edit | labelled sample |
| Stability | clusters present in baseline but absent after unrelated edits (should be 0) | baseline vs injected corpus |

Clone types: T1 identical modulo layout/comments; T2 identical modulo identifiers, literals, types;
T3 near-miss (statements added/removed/reordered/wrapped); T4 same behaviour, different structure.
T4 is reported but never gated: nothing syntactic can promise it.
Recall is only meaningful with a stated threshold: every number carries `minStatements`,
`minOccurrences`, `similarity` (bench default 6 / 2 / 0.85; product default occurrences is 3, bench uses 2
because an injection creates exactly one pair).

## 2. Mutation-based injection benchmark (automatic, deterministic)

Inspired by the Roy/Cordy mutation framework and Svajlenko's use of it with BigCloneBench.
Real code in, controlled edits, known answer out.

Pipeline (`bin/inject.dart`, seeded `Random`, sorted file lists, so same seed = same corpus):
1. Collect `.dart` from saropa_lints/lib, saropa_drift_advisor/lib, this repo's lib (1225 files).
   Keep `baseline/` (pristine) and `corpus/` (to be injected).
2. Candidates: functions/methods with a block body, >= 10 statements, 250..5000 chars, no parse errors.
3. For each operator, take unused candidates; pick a random different target file; copy either the
   whole function (renamed) or a 10-statement run (wrapped in a fresh function); apply the operator;
   re-parse (reject if the result no longer parses); append to the END of the target file so no
   existing line numbers shift. Truth records source range, target range, operator, expected type.
4. Decoys: 10 single-line statements, each from a different random function. Expected: no clone.

Operators (expected type): `exact`, `reformat` (T1); `rename_locals`, `literals_30pct`, `literals_all`,
`change_types`, `combo_t2` (T2); `swap_ops_1/3`, `delete_1/2/3`, `insert_1/2/3`, `reorder_indep`,
`reorder_any`, `wrap_if`, `wrap_if_else`, `combo_t3` (T3); `extract_callback`, `loop_to_foreach` (T4).
Extensions to add: change a parameter list, swap statement bodies of if/else, rename a called method
(T2 with different callee), inline a helper (T4), async<->Future.then (T4), cross-file multi-copy
(3+ occurrences), copy into a class method vs top-level.

Scoring (`bin/score.dart`) runs `CloneRunner.detectClusters` on `corpus/` and prints recall tables, the
decoy FP rate, and the background delta (clusters not touching any injection that are absent from the
pristine baseline run; should be ~0). Misses go to `misses.txt` for triage. `--gate T1=0.95,T2=0.8`
turns it into a CI check; `--json` emits machine-readable results.
Caveat: injected copies sit in real code that already contains clones, so a real cluster may absorb the
pair (still counted `found` if it contains the source). Sample size per cell is 10-15, so read
differences under ~20 points as noise; raise `--per-op` or average seeds for gating.

## 3. Public benchmarks and why they do not transfer

- BigCloneBench (IJaDataset, ~8M validated Java pairs, 43 functionalities, T1..WT3/4 by similarity band):
  Java only, function granularity only, labels from search heuristics + manual judging of a sample.
- SemanticCloneBench (Stack Overflow, Java/C/C#/Python), GPTCloneBench (LLM-generated semantic clones),
  Google Code Jam / POJ-104 / Project CodeNet (many solutions to the same problem, C/C++/Java/Python),
  CLCDSA (cross-language): all measure T4 / algorithmic similarity between independent solutions.
- None include Dart; none model Flutter idioms (widget trees, `copyWith`, generated `*.g.dart`), and
  their notion of clone is "same functionality", not "worth extracting into a shared util".
  Their pair counts reward detectors that report huge numbers of small functions.
Decision: do not port them. The mutation benchmark covers T1..T3 on the code we ship; the labelled
sample covers precision and usefulness, which no public set measures.

## 4. Labelled-sample protocol (actionable precision)

1. Run on 4+ real repos (the three above plus one unseen app) at product defaults.
2. Stratified sample 100 clusters: by score decile, by `nearMiss`, by occurrences (2, 3-5, 6+), by
   kind (function vs statement-run), fixed seed, sample frozen in `bench/labels/<run>.json`.
3. Two reviewers see only: member snippets, parameter table, suggested util, file paths. Label each:
   `accept` (would apply as suggested), `accept-edit` (right idea, util or params need edits),
   `real-but-skip` (genuine dup, not worth it: boilerplate, generated, tests, idiom), `false` (not a clone).
4. Metrics: raw precision = (accept+accept-edit+real-but-skip)/n; actionable precision =
   (accept+accept-edit)/n; strict = accept/n; report Wilson 95% CI. Cohen's kappa between reviewers must
   be >= 0.6 or the rubric is rewritten. Disagreements adjudicated and added to a rubric file.
5. Per `real-but-skip` / `false` label record a reason code (boilerplate, getter-chain, test fixture,
   generated, intentionally parallel, anti-unification wrong). Reason codes drive filter work.
6. Re-label only clusters whose member set changed; carry labels forward via a member-set signature.

## 5. Regression tracking in CI

- Job `bench` (nightly + on PRs touching `tool/scanner/lib/src/clones/**`): inject with 3 fixed seeds,
  `per-op 12`, score, upload `result.json` and `misses.txt` as artifacts, post a diff table to the PR.
- Hard gates (initial, to be ratcheted to measured value minus 5 points): T1 recall (found+partial)
  >= 0.95, T2 >= 0.85, decoy FP <= 5%, new-vs-baseline background clusters == 0,
  runtime on the 1225-file corpus <= 2x last release.
- Soft metrics (tracked, alert on drop > 10 points vs trailing median of 5 main builds): T3 recall,
  `found`-only (full coverage) rates, misattribution, cluster count on baseline (explosion = precision
  regression), p95 scan time.
- Precision: labelled sample re-scored when a PR changes clusters on the frozen 100; fail if a
  previously `accept` cluster disappears or actionable precision on the frozen set falls > 5 points.
- Every bug fix adds a fixture to `test/fixtures/clones` plus an operator/seed regression.

## 6. Measured (seed 1, 12 per operator, 1225 files; seed 2 / 15 per op agrees within ~5 points)

Recall = `found` (>= 50% coverage with the true source) / `found+partial`. Decoy FP: 0/29.

| Type / granularity | Current detector | With doc-comment normalizer fix |
|---|---|---|
| T1 | 46% / 46% | 71% / 88% |
| T2 | 33% / 38% | 62% / 85% |
| T3 | 16% / 34% | 35% / 79% |
| T4 | 14% / 32% | 36% / 91% |
| function-level | 39% / 45% | 85% / 99% |
| block-level (statement run) | 12% / 30% | 20% / 72% |

Finding 1 (dominant): `DefaultBlockNormalizer` starts at `function.beginToken`, which for a documented
declaration is the doc-comment token (comment tokens have no `next`), so every `///`-documented
function/method normalizes to 1-2 tokens and yields no statement windows. Using
`firstTokenAfterCommentAndMetadata` (verified in a private copy) lifts exact function copies from 60% to
100% and doubles block recall. Finding 2: statement-run clones are mostly `partial` even after the fix
(20% full coverage): window runs are merged only when shifted member sets match exactly, so the cluster
reports fragments rather than the whole copied run. Finding 3: delete_2/3, swap_ops_3, wrap_*, and
T4 loop rewrites only reach `partial` coverage; near-miss stage only sees whole functions/blocks.
Regenerate with: `dart run bench/bin/inject.dart --out DIR && dart run bench/bin/score.dart --dir DIR`.
