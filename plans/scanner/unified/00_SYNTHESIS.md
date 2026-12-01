# Unified logic fingerprint — synthesis

Inputs: `01`..`06` in this folder, `../dupes/01..10`, and what is built in `tool/scanner`.
Evidence tags: **[M]** measured on real code or a benchmark in this repo, **[P]** proven by construction/tests, **[K]** from literature or memory, **[?]** unproven.

## 1. The idea in one paragraph
Compute a normalised hash for every unit of logic — expression, line, branch arm, loop body, block, statement window, method — and for all children. Strip it the way a compiler does: comments and formatting gone; local variables collapsed to canonical indices; a sub-block's **free variables become numbered holes, which are its parameters**; literals and names abstracted at looser levels. Put everything in **one index** keyed by (level, hash). Then three products are just queries on it:

| Product | Query |
|---|---|
| Repeats inside a project | buckets with ≥2 project occurrences, largest first |
| Project code that duplicates `saropa_dart_utils` | project node in the same bucket as a library member body; hole k of the project node binds to parameter k of the util, so the call arguments are read straight off the match |
| Hand-written catalog rules | a rule's pattern compiled to a hole-shape hash (or kept as the matcher for patterns that are not whole subtrees) |

This answers the owner's point that "duplicates within a project" and "duplicates of the library" are one problem.

## 2. The ladder (what each level erases)
| Level | Erased | Use |
|---|---|---|
| L0 | comments, formatting | exact copies |
| L1 | local names (de Bruijn / first-occurrence), free vars → holes, local type annotations | renamed copies; **the level that gives exact call bindings** |
| L2 | + literal values | changed constants; main level for in-project repeats |
| L3 | + callee/member/type names (pure shape) | shortlist only — noisy **[M]** |
| L4 | + canonical idiom rewrites (oriented rewriting, R/D-tagged) | same logic written differently |
Every combine carries level tag, node kind and child count so levels and kinds cannot merge falsely **[P]**. 128-bit hashes; a hit is a candidate, never a proof (compilers do the same: hash filters, structural compare proves **[K]**).

## 3. What the prototype proved (`05_ulf_prototype.md`)
- **Speed/size [M]:** 1.14M lines (saropa_lints ×3) indexed in 5.2 s, 355 MB (~280 B/node). Hashing costs less than parsing.
- **Collisions [M]:** 55k nodes, 0 collisions at 128-bit; a 24-bit truncation reports 93, so the guard works.
- **Library hit rate on re-implemented members [M, optimistic]:** 150 util members re-implemented four ways; renamed/formatted/literal-changed found 150/150 at L1–L2, names changed 149/150 (130 only at L3). Caveat: the variant generator shares the hasher's implicit-`this` heuristic.
- **Real projects [M]:** 19 project nodes in saropa_lints hash-equal a util body at L1, **all 19 true duplicates** (addNotNull ×10, countItems ×4, percentageOf ×3 …); drift_advisor 0. L3 hits are noise. So real duplicates exist but are **rare in these two repos** — they are Saropa's own tooling, not idiom-heavy app code **[?]**.
- **In-project repeats [M]:** on drift_advisor ULF L2 covers 98% of the old `dupes` lines and 25/26 clusters, and finds 41 groups the old detector misses (repeated statement sequences). On lints it covers 90%; the old detector's extra clusters are short expressions and near-duplicates. L2 needs a size floor on data-like code (981× `static const LintCode…`).
- **Near-miss [M]:** MinHash over descendant hashes adds ~44% more pairs than exact on this repo's lib (20 on top of 91). This is the error tolerance we wanted: one differing child changes only its path to the root **[K: WL kernel = Merkle hash]**.

## 4. What the other workstreams add
| Piece | State | Role in the unified design |
|---|---|---|
| Detector core v2 (`clones/similarity`) | built, benchmark: whole fn 97%, runs 89%, T3 90%, 0 decoy FPs [M] | verification (banded token-LCS), medoid clustering, presets, stable ids — keep as the **verify/cluster stage** after ULF candidates |
| Anti-unification (`clones/au`) | built, 64 tests [P] | binds holes → parameters for cluster extraction; `matchPattern` for util binding when hashes differ at L2 |
| Assurance ladder (`assure`) | built, 35 tests [P] | grades every replacement; the min over layers; inline round-trip earns PROVEN |
| Inlining/composition (`inline`) | prototype, 19/20 constructed cases [M]; **0 extra matches on real repos** | extra hash variants (callee-inlined); composition DP — keep behind a flag until real-app evidence |
| Canonicalisation (`canon`) | being built | L4 rewriting; start with null/empty (30–40% of bodies [M]) |
| Library matching (`libmatch`) | being built | **overlaps ULF `libmatch`**; see §6 |
| Tests delta | built | follows the replacement: redundant / upstream / behaviour-diff |
| Catalog + verifier | 525 rules; 74/250 safe rules proven [M] | rules stay for non-subtree idioms and for human-curated messages |

## 5. Architecture
```
parse (analyzer AST, unresolved)  ──►  ULF hasher (one pass, all nodes, L0..L3, free-var holes, statement windows)
                                         │  (+ L4 rewrites, + callee-inlined variants, optional)
                    project files ───────┤
                    library lib/ (indexed once, shipped as an artefact) ─┘
                                         ▼
                      index: (level, hash128) → occurrences {file, range, holes, tokens, origin=project|library}
                                         ▼
      exact buckets ─► project repeats / library matches (L1 binds args)       MinHash-of-descendants LSH ─► near-misses
                                         ▼
      verify (token-LCS, size-dependent threshold) ─► cluster (medoid, subsumption) ─► bind (anti-unify) ─► assure (ladder)
                                         ▼
                 Findings (contract JSON) ─► fix/undo/provenance ─► tests delta
```
Key rules: parent-explains-child suppression; size floors on data-like and boilerplate code; library members filtered to stateless, non-Flutter (for pure-Dart projects), public; outermost match only; never `safe` unless the assurance ladder says PROVEN/VERIFIED.

## 6. Overlaps to resolve (decisions for the owner)
1. **`libmatch` vs ULF `libmatch`.** Two implementations of "project node equals util body". ULF's is hash-based, proven at 150/150 on re-implementations; the `libmatch` agent builds retrieval + LCS + binding. **Recommendation:** make ULF the candidate stage and keep libmatch's binding/verification/finding emission. Decide once libmatch reports.
2. **Old clone candidate generation vs ULF.** ULF L2 covers 90–98% of the old detector's lines and finds more sequences; the old detector finds short expressions and near-misses. **Recommendation:** keep the new detector-core verify/cluster stage, feed it ULF candidates, retire the old winnowing path after parity on the injection benchmark.
3. **Not yet measured:** ULF has **not** been run through `bench/bin/score.dart` or `score_lib.dart`. Do that before replacing anything.
4. **Default minimum occurrences** for `dupes`: 2 (matches the benchmark, finds pairs) or 3 (less noise).
5. **Strict verification default** is already decided (strict).

## 7. What is proven vs unproven
- Proven/measured: hashing speed and memory, no collisions at 128-bit, library hits on re-implementations, true-positive rate of L1 library hits in saropa_lints, detector-core recall on injected clones, 0 false positives on decoys.
- Unproven **[?]:** library-duplicate frequency in **real app code** (the two repos tested have almost none); inlining benefit on real code (0 extra); L4 canonicalisation recall (no labelled pair corpus); behaviour-equivalence beyond sampling; Windows/macOS behaviour; the VS Code extension in a real host.
- Known weak: Type-4 (algorithmic) clones — no hashing method delivers them **[K]**; L3 is a shortlist only.

## 8. Build order
1. **Benchmark ULF** through `score.dart` (injection) and `score_lib.dart` (library); compare with the old detector and the catalog. *Gate: ULF ≥ old detector recall at 0 FPs.*
2. **Persist the index** (content-hash shards under `.saropa_scan/`, incremental) and ship a **prebuilt library index** (generated at catalog-refresh time) so users without util sources can match.
3. **Wire ULF as candidate stage** into `dupes` and `libmatch`; apply size floors; connect AU binding and the assurance ladder; emit Findings.
4. **Dogfood on app code** (not Saropa tooling) to measure real library-duplicate frequency; adjust thresholds with the labelling tools in `bench/`.
5. L4 canonicalisation rules in measured-frequency order; inlining/composition behind a flag; MinHash near-miss layer on by `--fuzzy`.
6. Derive catalog rules automatically from proven high-confidence library matches (`libmatch --derive-catalog`).
7. Later/optional: kernel-based `--deep` confirm pass, daemon/LSP, cross-repo index.

## 9. Risks
Over-merging small nodes (size floors), boilerplate skew (IDF/size caps), order-blind sets (always verify order-aware), pair explosion (classes + diameter cap), hash-as-proof (never), analyzer internal API in the lexer (`_fe_analyzer_shared` pinned), implicit-`this` heuristics without resolution (use `--resolve` to confirm), executing code for evidence (opt-in, sandboxed).
