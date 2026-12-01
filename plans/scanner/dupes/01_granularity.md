# 01 Granularity ladder: lines -> statements -> blocks -> methods -> method groups -> classes/files

Status: research/design only. Scope: `tool/scanner/lib/src/clones/`.

## 1. What exists today (read from code)
- `block_extractor.dart` emits `CloneBlock`s of kind function / statements (sliding windows of `minStatements` plus a
  whole-block candidate) / expression. Each has token range, source offsets, `exactHash`, `structHash`.
- `clone_detector.dart`: Stage 1 buckets by `kind|structHash` (min 3 occurrences, overlap-deduped), `_mergeWindowRuns`
  glues adjacent statement windows into runs, Stage 2 winnowing inverted index (k=12, w=8, postingCap/maxPosting) for
  near-miss on functions + whole blocks, then `_subsume` + score `occ * avgTokens * distinctFiles`.
- `_subsume` sorts clusters by size and drops a cluster only if EVERY member lies inside an already-kept block's offset
  range. Gaps: (a) no notion of "parent cluster explains child cluster" when only some members nest; (b) no unit above
  a single function (no class/group/file level); (c) score is size-only, so a 3-line helper x40 can outrank a
  300-line class x2; (d) no clone *families* (A~B, B~C, A!~C are merged by union-find only).

## 2. Ranked ideas (value / cost)
1. **Maximal-clone merging + parent-explains-child subsumption** over the existing AST/offset model. M, high value.
   Cures triple-reporting; mostly generalises `_mergeWindowRuns` and `_subsume`.
2. **Class-level fingerprint (field set + member structHash multiset) -> base class / mixin / extension-type
   suggestion.** M, high value; Dart-specific, nobody else does it well.
3. **Method groups via co-occurrence mining (same set of >=2 method structHashes recurring in >=3 classes/files).** M-L,
   high value; this is the "extract to mixin/extension" signal that per-method clones cannot see.
4. **Granularity-aware ranking ("one finding per duplicated text", pick the level with best savings/effort).** S-M.
5. Co-call / co-change mining (call-graph "always called together", git log co-edits). L, medium; optional enrichers.
6. Suffix-array / suffix-tree maximal-repeat finder (CCFinder, iClones) as replacement for winnowing. L, low now:
   winnowing + inverted index is already near-linear and tolerant of Type-3; keep suffix arrays as an optional exact
   "maximal repeats" pass only if idea 1 proves too slow or too fragmented.
7. Learning/embedding detectors (Oreo, Deckard vectors, CloneWorks-style) - not worth it for this tool; skip.

## 3. Technique notes (where each fits)
- **CCFinder / suffix tree**: token-based, finds maximal repeated token substrings; excellent maximality, weak on
  Type-3 gaps. SA+LCP gives maximal repeats in O(n log n) build (or O(n) SA-IS); memory ~ 8-12 B/token -> 10M tokens
  ~ 100 MB, feasible but slower than hashing. Use only as cross-check.
- **NiCad**: normalise + pretty-print at function/block granularity, LCS compare inside buckets. Matches our
  structHash buckets; its "blind renaming / abstraction" knobs map to our exact vs struct hash.
- **Deckard**: characteristic vectors of AST subtrees + LSH; handles Type-3 at subtree level. Too heavy, but its
  *bottom-up subtree hashing* idea is exactly what we need for ladder levels (see 4.1).
- **SourcererCC / CloneWorks**: token-bag overlap with prefix-filter inverted index -> scales to 100M+ LOC. Our winnowing
  index already is this family; adopt the *prefix filter* (index only the rarest `n - ceil(t*n) + 1` tokens) if
  `lastCandidatePairs` grows. Posting caps stay as the safety valve.
- **Oreo/ML**: skip. **iClones**: incremental maximal-clone merging of token-runs -> our 4.2 pass.
- Scaling rule: hash-bucket (O(n)) for exact/struct, inverted-index winnowing for near-miss, never all-pairs; every
  ladder level above method is *tiny* (thousands of classes, not millions of tokens), so quadratic work there is fine.

## 4. Recommended design
Keep one record type, add a `level` and a parent link: `CloneCluster{level, children, parent, covers: Set<TextSpan>}`.
Levels: `stmtRun < block < method < methodGroup < class < file`.

### 4.1 Bottom-up subtree hashing (units)
Per file, walk AST once; for every declaration/statement-list node compute `h(node) = H(kind, [h(child)...])`
(Merkle, over the *normalised* token/AST form already used for structHash). Gives O(size) hashes for ALL subtrees,
so "same method" and "same class" are just bucket lookups; no re-tokenising.
```
hashClass(c): fields = sorted(structHash(f.typeless, f.name?))   // name kept: field names matter for mixin extraction
              methods = sorted(structHash(m) for m in c.members)  // multiset, order-insensitive
              return (H(fields), H(methods), multiset)
```
### 4.2 Maximal clone merging (statement/block/method)
```
runs = group adjacent statement-window clusters whose member sets have the same file-pair mapping and consecutive
       window index (existing _mergeWindowRuns). Allow gap<=g statements (Type-3) when both sides skip <=g
       statements AND a gap-filled similarity >= sim.
extend: while all members' next sibling statement has equal structHash -> grow (maximal). Stop at block end.
```
Cost O(total members). Result: each duplicate is represented once at its maximal extent.
### 4.3 Subsumption (replaces `_subsume`)
Cluster C is *explained by* parent P when >= `explainRatio` (default 0.8) of C's members lie inside P members AND
|occ(C)| <= |occ(P)| * (1+slack). Use an interval tree per file (sorted offsets) -> O(m log m).
If C has MORE occurrences than P (helper used also outside P), keep both and mark C `independent` (it is a
better util candidate than P). Never delete; set `parent`, output only roots by default (`--show-nested` shows children).
### 4.4 Method groups
```
for each class/extension/mixin K: S(K) = set of method structHashes (only those already in clusters, occ>=2).
frequent-itemset mining (Apriori/ECLAT, min support = minOccurrences classes, min size 2, max size ~12):
   tid-lists: hash -> set(classId); intersect to grow itemsets; keep CLOSED itemsets only.
group = (itemset, classes). Value = sum(tokens of methods) * (support-1).
Optionally refine by "same callers": methods in itemset invoked by the same set of call sites (co-call, from the
   unresolved invocation names already in the token stream) -> raises confidence, lets us split mega-groups.
```
Closed-itemset restriction prevents combinatorial explosion; cap postings of methods in >200 classes (getters,
`toString`, `hashCode`, `==`, `copyWith` get the Dart boilerplate treatment below).
### 4.5 Class/file level
- Jaccard over method-hash multisets + field sets, bucketed by MinHash/LSH (128 perms, 32 bands x 4). Pairs >= 0.8
  (`--class-similarity`) => class clone family. Whole-file: Merkle hash of top-level decl hashes.
- Suggestion type decided by shape: identical fields+methods -> shared **base class** (or delete one, re-export);
  shared methods only, no fields -> **mixin** (stateless) or **extension** (if all use one receiver type);
  shared fields + methods across unrelated types -> **mixin with fields** or composition class; value-like
  wrappers over one field -> **extension type** (Dart 3.3+); pure data records -> **record typedef**/shared model.
### 4.6 Families
Cluster graph edges = similarity >= t. Use union-find for exact; for near-miss take connected components then
split with a medoid check (member must be >= t to the medoid, else becomes its own family). Report medoid as
the "canonical" body and per-member diff = anti-unifier output (existing `anti_unifier.dart`).

## 5. Ranking / which level to report
Compute for each cluster `savings = (occ-1) * tokens - costToCentralise`, where cost = call-site tokens*occ +
parameters*k (anti-unifier hole count) + `levelCost` (class/mixin/base 40, method 10, stmt-run 15).
Per duplicated span pick the **highest-level ancestor whose savings >= 0.9 * best descendant savings**; otherwise
the descendant (a mega-class with 1 shared helper must not hide the helper). Penalise hole count: >4 params or
holes > 25% of tokens => demote one level or drop. Tie-break: more distinct files, then fewer holes.
Output: root finding + `related`/`children` ids (fits ARCHITECTURE Finding.related). Mark `kind:"duplicate"`
with `granularity` field.

## 6. Dart specifics
- Dart has no multiple inheritance: base-class suggestion only if the classes have no other superclass; else mixin.
- `mixin on X` vs `extension on X`: extension if methods only use public members of one receiver type and no
  state; mixin if they touch fields/`super`. Extension names can collide: warn on same-name member in scope.
- Extension types: only for single-field wrappers (`class Id{final int v;...}` with forwarding methods).
- Records: same-field data classes with only getters/==/hashCode/copyWith -> suggest record / shared model.
- Generated and boilerplate (`==`, `hashCode`, `toString`, `copyWith`, `toJson`/`fromJson`, `*.g.dart`, `*.freezed.dart`,
  `@override` getters, widget `build`/`createState`) are down-weighted or ignored at group/class level, otherwise
  every data class "matches". Treat as `boilerplate` clusters, report once as "consider code-gen".
- Flutter: `StatelessWidget` build bodies differ in literals; rely on structHash (literals abstracted) and
  limit holes. Tests (`test/`) excluded by default (setUp repetition is intentional).

## 7. User-facing parameters
`--min-occurrences 3` | `--min-statements` | `--similarity 0.85` | `--level stmt|method|group|class|auto` (default auto) |
`--class-similarity 0.8` | `--group-min-size 2` `--group-min-classes 3` | `--explain-ratio 0.8` | `--max-holes 4` |
`--show-nested` | `--include-tests` | `--ignore-boilerplate` (on) | `--min-savings-tokens 60`.

## 8. Risks
- Over-merge: gap-tolerant maximal merging joins unrelated code -> require same file-pair mapping and per-gap check.
- Explosion of itemsets on shared boilerplate -> closed itemsets, posting caps, boilerplate filter.
- Class suggestions that cannot compile (own superclass, private-member access across libraries, `part` files):
  mark `safety: review`, never auto-fix. Mixin/extension `extensionForm` only emitted when anti-unifier holes are 0.
- Ranking heuristics unstable between runs: deterministic sort (savings, files, path), snapshot tests.
- Unresolved AST (no types): receiver types unknown, so extension-vs-mixin choice is heuristic; label confidence.
- Memory: Merkle hashes are 8-byte ints (not SHA strings) in the in-memory index; keep SHA only for report ids.

## 9. Test plan
Fixtures in `tool/scanner/test/fixtures/clones/granularity/`: (1) 3 identical 12-stmt runs inside 3 identical methods
-> exactly 1 finding at method level; (2) same but one method also used elsewhere with the helper alone x5 -> both
reported, helper `independent`; (3) 4 classes sharing 3 methods + differing others -> 1 method-group (mixin);
(4) 2 identical classes -> class finding with base-class form; (5) near-miss family A~B~C chain -> medoid split;
(6) data classes with only `==/hashCode/copyWith` -> boilerplate bucket, no class finding; (7) extension-type candidate;
(8) generated files ignored. Property test: no output span fully contained in another output root span unless flagged
`independent`. Regression: golden JSON of this repo's `lib/`; benchmark 1M-line synthetic corpus, assert
runtime < 2x linear and `lastCandidatePairs` bounded.

## 10. Effort
Phase 1 (4.2 + 4.3 + ranking 5): M. Phase 2 (4.1 class hash + 4.5 + Dart suggestions): M. Phase 3 (4.4 method groups
incl. co-call enrichment): M-L. Co-change from git log: L, optional. Suffix-array cross-check: L, deferred.
Overall: L, delivered in the phases above (each shippable alone).
