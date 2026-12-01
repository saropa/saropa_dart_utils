# 03 - Fuzzy matching and user tuning (saropa_scan clones)

Status: design research. Baseline read: `hashing.dart` (SHA-1 exact/struct, winnow k=12 w=8),
`clone_detector.dart` (stage 1 struct-hash buckets; stage 2 winnow inverted index, Jaccard of
fingerprint sets >= `similarity` 0.85, union-find). Findings below build on that.

## 1. Metrics: what each really measures
| Metric | Measures | Cost | Role |
|---|---|---|---|
| Struct-hash equality (L0-L3 abstraction) | identical token shape after abstraction | O(n) | exact tier, 100% |
| Winnowing Jaccard (current) | shared k-gram fingerprints / union; ~ shared *contiguous* runs >= k | O(n) | candidate gen + cheap score |
| Token-set Jaccard (unigram/bigram) | same vocabulary, ignores order | O(n) | rejects/flags reordered code only; NOT a score |
| Token LCS / edit distance | ordered similarity, tolerates inserts/deletes | O(n*m), banded O(n*d) | verifier; gives matched/mismatched tokens for explanation |
| AST tree edit distance (APTED/Zhang-Shasha) | structural edits on trees | O(n^2-n^3) | optional "deep verify" for top-N pairs only; too slow broadly |
| NCD (zlib/zstd) | shared information of two strings | O(n) but noisy < ~500 B | exploratory only; unreliable on small blocks, not explainable |

Key facts: winnowing guarantees detecting any shared run >= w+k-1 = 19 tokens, but Jaccard on
fingerprints is NOT edit similarity: one edit every 10 tokens kills all 12-grams (score ~0 even
though LCS ~90%). So fingerprints are for *finding candidates*; the user-facing % should come
from a verifier on the aligned token sequences.

## 2. One user-facing % over a layered pipeline
User-facing `similarity` S = **token-LCS ratio** = 2*LCS / (nA + nB) on the abstracted token
streams (equivalently 1 - normalized edit distance with indel cost 1). Exact tiers report 100%.
Layers (each only passes survivors down):
1. L0 buckets: structHash equal -> S=1.0 (already implemented).
2. Candidate gen: inverted winnow index (current) OR MinHash(128 perm)+LSH banding when the
   corpus > ~20k blocks. Candidate cut is *recall-oriented and derived from S*, not user-visible:
   need shared fingerprints >= f(S, n). Use a loosened k: `k_eff = clamp(round(8*S_min), 5, 12)`
   (lower S -> shorter k-grams so edits don't wipe out all grams); w = k-4.
3. Verify: banded LCS (band = (1-S)*max(nA,nB)) on candidate pairs; length-ratio prefilter
   (min/max >= S) rejects most pairs for free; early abort when band max cannot reach S.
4. Optional: AST edit distance for the top-N clusters when user asks "why different".
Output of 1-3 is the **similarity graph**: edge (a,b,S_ab, lenA, lenB, matched ops). Store all
edges with S >= S_floor (the lowest preset, 0.60) once.

Clustering: single-linkage union-find (current) chains A~B~C where A!~C; at 0.85 acceptable,
at 0.6 it makes giant blobs. Use **average-linkage-ish**: union only if edge S >= threshold AND,
at cluster-close, report `minSim` and `meanSim`; split clusters whose min-edge < threshold-0.15
via greedy "medoid + members within threshold of medoid" (leader clustering, medoid = max degree).

## 3. What % means vs block size (size-dependent thresholds)
Edit-count equivalents: 90% on 20 tokens = 2 edits (could be one renamed arg); on 400 tokens =
40 edits. Small blocks hit chance matches on boilerplate (getters, `if (x == null) return`).
Effective threshold: `S_eff(n) = S_user + (1 - S_user) * c / sqrt(n)`, c=3 -> n=20 adds ~0.67*(1-S)
(user 0.85 -> 0.95), n=100 -> +0.3*(1-S) (0.895), n=400 -> +0.15*(1-S) (0.9). Floor: absolute
max edits `E = floor((1-S)*n)`, also require E <= maxInsertions (knob). Below `minTokens` never
fuzzy, only exact tier. Show raw S plus "~N token edits" in UI so size effect is visible.

## 4. Presets and knob list
| Knob | strict | balanced (default) | loose | exploratory |
|---|---|---|---|---|
| similarity S | 0.95 | 0.85 | 0.75 | 0.60 |
| minTokens (fuzzy) | 60 | 40 | 30 | 20 |
| minStatements | 6 | 5 | 4 | 3 |
| minOccurrences | 3 | 3 | 2 | 2 |
| maxGap/insertions (tokens, contiguous inserted run) | 2 | 8 | 20 | 40 |
| abstraction level (see below) | L1 | L2 | L3 | L3 |
| ignoreTypes | no | no | yes | yes |
| callOrderSignificant | yes | yes | no (set-compare calls) | no |
| crossFileOnly | yes | no | no | no |
| includeTests | no | no | yes | yes |
| excludeBoilerplate | yes | yes | yes | no |
Abstraction levels: L0 exact tokens; L1 locals alpha-renamed (`$0..`, existing `sliceTokens`);
L2 L1 + literals collapsed by kind (`STR`,`NUM`; "ignore literals"); L3 L2 + member/method names
and type names -> `ID` ("ignore identifier names", "ignore types"). Knob->level is derived, but
each of ignoreLiterals / ignoreIdentifiers / ignoreTypes stays an independent toggle.
Boilerplate = fingerprints in > maxPosting blocks (already skipped), plus a denylist: `==`/
`hashCode`/`toString`/`copyWith`/`toJson`/`fromJson`, `build()` leaf widgets, generated files
(`*.g.dart`, `*.freezed.dart`), single-return getters. Counting `minOccurrences` is on distinct
non-overlapping spans (existing `_dedupeOverlaps`).
Preset resolves to a flat `CloneOptions`; any explicit knob overrides it; UI shows "balanced +2".

## 5. Live tuning preview (no re-run)
Run once at `S_floor` with the loosest abstraction the user may select, persist the graph:
edges `(a,b,S)` per abstraction level (3 graphs max; L1/L2/L3 computed lazily on first use),
blocks `(id,n,files,isTest,isBoilerplate)`. Cache file `.saropa/clone_graph.bin` keyed by
file content hashes (incremental: only recompute edges touching changed blocks).
Preview = pure function `clusters(graph, opts)`: filter edges S >= S_eff(n), apply cheap
block filters, union-find, drop clusters < minOccurrences. 100k edges ~ <20 ms, so a slider
can recompute per input event. Return `{clusterCount, blockCount, estLinesSaved, delta vs
current}` plus a histogram of edge S so the UI shows "0.80 -> 41 clusters, 0.85 -> 27,
0.90 -> 19". Knobs that change *candidate generation* (minTokens below graph floor, abstraction
level not yet built) show a "needs rescan" badge instead of a number.

## 6. Explainability
Per pair, from the banded LCS alignment, emit ops `[=,=,-,+,~,=...]` over the *original* tokens
(map abstract token -> source offsets). UI: side-by-side diff with matched tokens dim,
mismatches highlighted, and a summary: `S=0.87: 52/60 tokens aligned, 5 renamed, 2 literals
differ, 1 inserted run (3 tokens)`. Classify mismatches by cause (identifier, literal, type,
inserted statement, reordered call) so the user sees which knob would absorb them: "ignoring
literals would raise this to 0.93" (precompute S at each abstraction level for displayed pairs).
Cluster level: show min/mean S and the anti-unifier template (`anti_unifier.dart`) with holes =
the mismatching positions; holes count is the parameter count a util would need (sanity
check: > 4 holes -> flag "weak extraction candidate").

## 7. Calibration on labelled data
- Corpus: saropa demo project + saropa_dart_utils itself + 2-3 other Saropa repos (e.g. contacts,
  drift advanced). Sample pairs stratified by S bucket (0.5-1.0 in 0.05 steps) and by size bucket
  (<40, 40-100, >100 tokens); ~40 pairs per cell x ~ 8 cells ~ 300-400 pairs.
- Label (3 labels, one human pass, ~1 h): `extract` (a shared util is clearly right),
  `similar-ok` (real duplicate but extraction not worthwhile), `noise` (boilerplate/coincidence).
  Store in `tool/scanner/test/clones_labels.jsonl` `{a,b,label,S}` with source-pinned snippets
  so labels survive edits.
- Positive = extract (+ optionally similar-ok for "recall" view). Per size bucket compute
  precision(S) and recall(S); choose smallest S with precision >= 0.8 (balanced), 0.9 (strict),
  0.6 (loose), none (exploratory). Fit `c` in S_eff(n) by least squares so the per-bucket S
  thresholds collapse to one curve. Re-run in CI (`dart test`) as a regression gate: precision at
  balanced must not drop > 3 points. Seed expectation (unverified, calibrate): 0.85-0.9 at
  n~40, 0.8 at n>150.
- Also add synthetic mutants of known clones (rename, literal change, insert 1/3/8 tokens,
  reorder 2 statements) to measure recall independent of human labels.

## 8. UX
Config (`saropa_scan.yaml`):
```yaml
clones:
  preset: balanced          # strict | balanced | loose | exploratory | custom
  similarity: 0.85          # overrides preset
  min_tokens: 40
  ignore: { literals: true, identifiers: false, types: false }
  call_order_significant: true
  cross_file_only: false
  include_tests: false
  overrides:                # per-folder, glob keys, nearest match wins, merged over root
    "lib/generated/**": { enabled: false }
    "test/**":          { preset: loose, min_occurrences: 2 }
```
CLI: `saropa_scan clones --preset loose --similarity 0.8 --ignore-literals --cross-file-only
--min-tokens 30 --explain clone-007 --sweep 0.6:0.95:0.05` (sweep prints the cluster-count
table from the cached graph; `--explain` prints the aligned diff).
VS Code: Clones panel header = preset dropdown + similarity slider (0.60-1.00, snap 0.05) +
live "27 clusters (+8)" counter from the preview (section 5, message to the scanner process over
the existing NDJSON channel: `{"event":"preview","opts":{...}}` -> `{clusters,blocks,hist}`);
gear opens the full knob list as checkboxes; per-folder override via context menu on a folder
("Clone settings for this folder...") writing the `overrides:` block. Each cluster row shows S as
"87% (~4 edits)" with the diff view one click away; a "Not a duplicate" action stores a
suppression keyed by struct hash (feeds the labelled set).

## 9. Pseudocode
```
scan(files, floor=balanced-loose floor):
  blocks = extract(files, minStatements=floor.minStatements)       # existing extractor
  for lvl in needed levels: toks[b][lvl] = abstract(b, lvl)         # L0..L3
  graph = {}
  for lvl:
    exact = bucket by hash(toks[b][lvl])                            # S = 1.0 edges
    kEff = clamp(round(8*S_floor), 5, 12)
    index = invertedIndex(winnow(toks[b][lvl], kEff, kEff-4) for b)
    for (a,b) in candidates(index, postingCap, neighbourWindow):    # or MinHash-LSH if N > 20k
      if overlaps(a,b) or lenRatio(a,b) < S_floor: continue
      S = bandedLcsRatio(toks[a][lvl], toks[b][lvl], band=(1-S_floor)*max(n))
      if S >= S_floor: graph[lvl].add(a, b, S, alignmentRef)
  save(graph)
clusters(graph, opts):                      # pure, run per slider event
  E = [e for e in graph[opts.level] if e.S >= sEff(opts.S, min(e.na, e.nb)) and e.maxInsertRun <= opts.maxGap
       and passBlockFilters(e.a, e.b, opts)]       # tests, boilerplate, crossFile, callOrder
  groups = leaderCluster(E)                 # medoid + members within threshold
  return [g for g in groups if distinctNonOverlapping(g) >= opts.minOccurrences]
sEff(S, n) = min(0.99, S + (1 - S) * 3 / sqrt(n))
```

## 10. Recommended defaults and implementation order
Defaults: preset `balanced` (S 0.85, size-adjusted), L2 abstraction, minTokens 40, minOcc 3,
exclude boilerplate, tests off. Order: (1) swap Jaccard verdict for banded-LCS verifier, keep
winnow only as candidates; (2) persist graph + `clusters(graph, opts)` pure function; (3) presets
+ yaml/CLI; (4) explain alignment; (5) labelled set + CI gate; (6) VS Code slider.
Open risks: single-linkage chaining at low S; LCS cost on 1k+ token blocks (cap n, fall back to
fingerprint Jaccard); abstraction L3 explodes candidate counts (raise postingCap handling).
