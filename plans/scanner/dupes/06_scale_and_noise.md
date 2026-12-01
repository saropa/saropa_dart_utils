# 06 - Scaling to huge repos and noise control (duplicate-code detector)

Status: design research, no code changed. Baseline = `tool/scanner/lib/src/clones/`.

## 0. Where the current code stops scaling (read first)
- `CloneDetector.detect(Map<String,FileUnit>)` holds every file's full normalized token list (`FileUnit.tokens`, `List<NormToken>` with 3 Strings each: exact/struct/local) plus all `CloneBlock`s in RAM. This is the ~1.2 GB at 5k files (~240 KB/file): token objects, not fingerprints, dominate.
- `_nearMiss` builds `Map<int,List<int>>` index (boxed ints, ~60-80 B/entry) and `counts: Map<int,int>` keyed `a*n+b` (pair table; O(P) boxed entries, P = candidate pairs). Posting lists >`postingCap`(40) use a +-4 neighbour window; >`maxPosting`(1500) are dropped silently. Both are unreported approximations.
- Type-3 (near-miss) only for whole `function` / whole-`statements` blocks; windows are exact-only (`_mergeWindowRuns`).
- Cluster IDs are rank-derived (`clone-001..`): they change whenever any score changes -> no baseline possible.
- Score = occurrences * avgTokens * distinctFiles: size-only, no interestingness/churn/risk.
- Isolates exist only for extraction (`clone_runner.dart`); detection is single-isolate, all-in-memory.

## 1. Persistent index in `.saropa_scan/clones/`
Goal: scan cost proportional to changed files; detection never needs token streams in RAM.

Layout (all little-endian, fixed-width, append/rewrite per shard):
```
.saropa_scan/clones/
  manifest.json        schema_ver, k, w, normalizer_ver, minStmts, pkg table, file table checksum
  files.idx            fixed 32 B rows: fileId u32 | pathHash u64 | contentHash u64 | mtime u64 | nBlocks u32
  shard/<h2>/<contentHash>.blk   per-file shard (h2 = first 2 hex chars: 256 dirs)
  inv/part-00..63.run  sorted posting runs (see 3)
  clusters.db          stable cluster records (see 6)
```
- Shard key = 64-bit xxh3-style hash of file bytes (not mtime; mtime is only a fast pre-filter). Rename/move or identical vendored copies share one shard -> free dedup of copies in monorepos. Shard invalidation also on `normalizer_ver`/k/w change (manifest mismatch = lazy full rebuild, logged).
- Shard record per block (fixed 48 B header + varint payload): kind u8, stmtCount u16, tokCount u32, offset/end u32 x2, line range, structHash u64 (truncate SHA-1 to 64 b; 2^-64 per pair is fine, verify on cluster emit), exactHash u64, `fpCount u16`, then fp array of u64 winnowing hashes sorted ascending (delta+varint -> ~3-4 B/fp), plus 16-bit "shape sketch" (see 2). No tokens stored; tokens re-lexed lazily only for clusters that reach reporting (anti-unifier needs them for <= topN clusters).
- Size: ~1 fp per 8 tokens (w=8) -> 300 B/function avg. 1M LOC ~ 40k functions ~ 12 MB shards + headers; 10M LOC ~ 150 MB on disk. Fits page cache; read via `RandomAccessFile.readInto` with a 1 MB window (Dart has no portable mmap; streaming sequential reads of sorted shards give the same effect).
- Incremental update: stat walk (O(files), ~1 us/file) -> changed set = contentHash miss. Cost O(changed tokens). Deleted files: tombstone in `files.idx`, compact when tombstones >20%. Write via temp+rename (atomic; crash-safe; concurrent scans take an advisory lock file).
- Detection phase reads only inverted runs (+ shard headers for candidates). Peak RSS target: < 300 MB at 10M LOC regardless of file count (vs 1.2 GB at 5k files today).

## 2. Candidate generation: MinHash+LSH vs inverted index vs suffix arrays
| Method | Time | Memory | Recall (Type-3, J>=0.85) | Verdict |
|---|---|---|---|---|
| Inverted winnow index (current) | O(sum over postings p^2) worst; capped | O(total fps) | exact above threshold except capped lists | keep as core, fix the caps |
| MinHash (128 perms) + LSH banding (b=32 bands x r=4 is wrong for 0.85; use b=16,r=8 -> S-curve midpoint ~0.71, P(cand | J=.85)=1-(1-.85^8)^16 = 0.9995) | O(N*128) hash + O(N) bucket | 16 buckets/block, fixed 8 B each -> O(N) flat, no skew blowup | probabilistic; no per-fp posting skew problem | best for the "popular fingerprint" problem and for cross-repo |
| Suffix array / suffix automaton over token stream (Type-2 maximal repeats, CCFinder-style) | O(T log T) build, T = total tokens (10M LOC ~ 100M tokens -> 800 MB int32 SA) | too big in RAM; external SA possible but heavy | exact for contiguous maximal repeats, poor for Type-3 gaps | rejected as primary; optional for "maximal repeat extension" on already-found clusters only |
Decision: hybrid. (a) Exact tier: structHash bucket join (unchanged, now sorted-run external join). (b) Near-miss tier: winnow fps (cheap, already built) generate candidates through the inverted runs, but replace the "drop/neighbour-window" hack with MinHash-of-fingerprint-set band keys for blocks that touch any fp with posting > postingCap. I.e. fp postings <= cap use exact pair counting; blocks whose fps are all high-frequency go through LSH bands (b=16,r=8 over 128 min-hashes of the fp set, stored in shard: 128 x u16 = 256 B... store 64 x u32-folded is enough -> choose 16 band keys x u32 = 64 B/block). Verification is always exact Jaccard over stored sorted fp arrays (merge-walk O(la+lb)).
- Extend Type-3 beyond whole functions: index winnow fps of every `statements` window too, but only emit pairs from windows whose fp-set overlaps in >= 3 consecutive selected fps (diagonal/run consistency, like BLAST seeds); gives gapped clones without O(n^2) window pairs.

## 3. Bounded-memory clustering
Problem: `counts` pair map and `parent` array are O(P) and O(N) boxed.
- Partition by hash prefix: map each fp / band key to partition `h >> (64-6)` (64 partitions). Pass 1 (streaming): for each block emit (fpHash,blockId) to partition run file `inv/part-XX.run` (buffered 64 KB per partition, external sort per partition when >64 MB, k-way merge). Pass 2: per partition, load only that run (<= ~100 MB), emit candidate pairs (a<b, count) into a pair spill file `pairs-YY` partitioned by `a % 64` so every pair's counts land together; aggregate counts by sort+RLE (no hash map). A pair is only candidate if count >= ceil(sim*minFp) filter applied after aggregation.
- Verification edges (a,b,sim>=thr) stream into union-find backed by `Int32List` parent + `Uint8List` rank (N=4M blocks -> 20 MB). Union-find is the only O(N) structure and stays flat typed arrays; path-halving gives ~alpha(N) per op. Total: O(P log P) external sort, O(P alpha(N)) unions; P bounded by per-fp cap logic below.
- Big-cluster guard (replaces silent `maxPosting` drop): a posting list of size p > cap is a "family". Do not enumerate p^2/2 pairs: link each member to the posting's `r` pseudo-random anchors (r=3, chosen by hash of blockId) -> O(p*r) edges, with union-find this still connects true families w.h.p. (and the exact Jaccard check prunes false links). Record `capped_postings` count and the largest family size in the run report (see 5).
- Pair-count memory worst case at cap=40: sum p(p-1)/2 <= 780 pairs per fp -> spilled, not in RAM.
- Reduction before everything: boilerplate filter (7) and size floor drop ~30-50% of blocks first, so P shrinks quadratically.

## 4. Monorepo / cross-package / cross-repo
- `manifest.json` pkg table: pkgId from nearest `pubspec.yaml` (melos/workspace aware). Each block carries pkgId u16. Per-package shards are the same content-hash shards; per-package inverted runs are not needed - one global run set, pkgId is a column.
- Modes: `--scope package` (default; only intra-package pairs reported, cheap), `--scope workspace` (cross-package; tag clusters "spans N packages" - these are the highest-value extractions into a shared package, boost x1.5), `--scope external <index dir>`: read-only secondary index (e.g. a company-wide shared `.saropa_scan` published as artifact; fingerprints only, no source -> shareable). Cross-repo join = merge of sorted runs, same code path.
- Vendored/third_party/generated dirs: indexed flagged `ext=1`, never a primary report member, but allowed as the "reference side" ("this copy-pasted from vendored X").
- CODEOWNERS/ownership: resolve per block via path glob -> team; cluster owner set; "cross-team cluster" is flagged (refactor needs coordination = higher risk, see 8).

## 5. Parallelism, budgets, progress, graceful degradation
- Isolates: extraction already via `Isolate.run`; add (a) per-partition candidate/verify jobs (64 independent partitions -> embarrassingly parallel, `jobs` default cores-1), (b) a fixed worker pool pulling partition ids, results returned as typed-data (`TransferableTypedData`, no copy). Union-find merge is a single-isolate final pass over the verified-edge spill (sequential read of ~12 B/edge).
- Complexity targets (single core, estimated): lex+normalize 1.5 us/token -> 10M LOC (~100M tokens) ~150 s/core, so ~25 s on 8 cores, only for changed files; fp+shard write O(T); candidate gen O(F log F) with F ~ T/8 = 12M fps -> external sort ~10 s; verification ~ P*(la+lb) ~ 2M pairs * 60 ~ 0.1 s*... measured to be validated in benchmarks.
- Time budget `--budget 120s` and `--max-rss 1GB`: phases are checkpointed (index build is resumable per shard). Budget scheduler order: exact tier -> near-miss on recently changed (git) files -> near-miss rest by descending file churn -> windows. When the budget is hit, stop and emit the report with `"complete": false`.
- Degradation ladder (each step recorded): 1) raise min block size (stmts 6 -> 10); 2) sample: keep fps with `hash % m == 0` (m=2,4,... "winnow-of-winnow", preserves Jaccard estimates, halves index); 3) cap per-fp postings tighter (family anchors r=2); 4) skip near-miss tier (exact only); 5) skip files > 5k LOC / > 2 MB tokens. Report block: `{"complete":false,"degraded":["sample=1/4","skipped_files":37,"capped_postings":912,"phases_done":[...]}` and a one-line human "Results may be incomplete: <reason>, re-run with --budget 600s". Never silent: today's `maxPosting` drop and window-neighbour approximation must emit these counters.
- Progress: extend NDJSON events (`{"event":"progress","phase":"index","done":N,"total":M,"etaSec":..}`) every 250 ms / 1% - same protocol as ARCHITECTURE.md event stream.

## 6. Stable cluster IDs, baselines, suppression
- Cluster ID = `c_` + base32(first 8 B of hash of sorted set of member *anchor keys*), but pure member-set hashes break on any edit. Use a two-level scheme: (1) `shapeId` = hash(medoid structHash) - stable while the shared body is unchanged; (2) for edited clusters, match old->new by max member overlap (Jaccard of memberKeys >= 0.5) against `clusters.db` and inherit the old ID (greedy, one-to-one; splits keep ID on the largest part, merges keep the oldest). memberKey = (pkgRelPath, enclosingName, ordinal-in-name, structHash-of-body) - survives line shifts and moves within file; falls back to (file, structHash).
- `clusters.db` (JSONL, sorted by ID): id, firstSeen (git sha/date), lastSeen, memberKeys, status (open | accepted | fixed), note, scoreHistory[last 5].
- Baseline: `saropa_scan clones --baseline-write` stores all current IDs; later runs report only NEW ids or clusters whose occurrences grew by >= 1 or similarity/size crossed 2x ("regression mode" for CI, exit code != 0 only for new). Suppression sources, in order: inline `// saropa:ignore-clone[reason]` on the function (attached to block via range), `.saropa_scan/ignore_clones.yaml` entries (id, glob pairs, `until:` expiry date, mandatory reason), baseline file. A suppressed cluster auto-revives if members grow by >= 2 or it is older than expiry. Suppression is by ID, so a re-ordered ranking no longer invalidates it (the current `clone-001` ranking IDs must be dropped).

## 7. Noise: boilerplate suppression (pre-index filters, cheaper than post-filtering)
Run on AST before blocks enter the shard (also shrinks N and P):
- Skip files: `*.g.dart, *.freezed.dart, *.mocks.dart, *.gr.dart, *.config.dart`, header `// GENERATED CODE` / `// coverage:ignore-file`, `l10n/app_localizations*.dart`, `lib/generated/**`.
- Skip/flag blocks by shape (tag `boilerplate=<kind>`, kept in index but excluded from reports unless `--include-boilerplate`): `toJson/fromJson/toMap/fromMap` whose body is one literal/ctor with only field reads; `copyWith`; `operator ==`, `hashCode` (Object.hash/hashAll); `toString`; plain constructors/factories that only assign/forward (initializer-list only, redirecting); trivial getters/setters (single return/assignment of field); one-statement delegates `=> _x.foo(a,b)` (<= 1 call, args are params); import/export/part blocks (not in blocks today? verify - windows should never start in directives); widget `build()` skeletons: body is Scaffold/Padding/Column nesting where >=80% of tokens are constructor calls + named args (measure `callNamedArgRatio`); enum `switch`/switch-expression mapping enum->literal (all arms single literal/const returns); const data tables and big list/map literals (literal-token ratio > 0.7).
- These shape rules are tiny predicates over (kind, stmtCount, token-class histogram) stored in the block header, so re-tuning needs no re-lex: header keeps 12-bucket token-class histogram (ident, literal, keyword-control, call, operator, named-arg, ...) = 12 B.

## 8. Interestingness, ROI, ranking
Per-block features from the histogram (no extra pass): H_tok = Shannon entropy of struct-token multiset (bits/token); D_id = distinct identifiers / tokens; CF = control-flow nodes (if/for/while/switch/catch/&&/||/?:) ; CD = distinct callee names; litRatio. Interest I = clamp(0.35*norm(H_tok) + 0.25*min(CF/6,1) + 0.25*min(CD/8,1) + 0.15*D_id) * (1 - litRatio)^1.5. Hard floor: I < 0.25 -> dropped as "data/boilerplate" (a repeated 10-line list literal has H~2.1, CF=0, CD=0 -> I~0.1).
ROI per cluster: `ROI = savedLoc * churnFactor * interest / (1 + risk)`
- savedLoc = (occ - 1) * avgLoc - (helperLoc ~ avgLoc*0.4 + params*2); require > 15.
- churn: from `git log --since=12mo --numstat` (one streaming pass, ~2 s for 100k commits; cache per HEAD sha) -> per-file commits c_f and last-touch age. churnFactor = 1 + log2(1 + sum member c_f / occ) (hot dup = bugs fixed in N places) * ageDecay(0.5 if all members untouched > 2y, dead-ish code); co-change bonus: members edited in same commit >= 2 times => x1.5 ("clones that actually move together").
- risk = 0.5 * crossPkg + 0.5 * crossOwner + 0.3 * nearMissDivergence(1 - similarity)*10 + 0.4 * lowTestCoverageHint (no test file mirror) + 0.3*publicApiMember.
- Params tolerated: anti-unifier hole count h: penalty 1 + 0.25*max(0,h-3).
- Replaces `occurrences*avgTokens*distinctFiles`; keep old score as `rawScore` field for back-compat.

## 9. Dedup across granularity levels
Today `_subsume` is containment-by-offset with a size-descending greedy pass, which only suppresses clusters fully inside kept ones. Improve: build a cluster containment DAG: C1 < C2 if every member of C1 lies inside a member of C2 and |occ| equal-or-greater coverage; report the *maximal* cluster, attach smaller ones as `subClusters` (collapsed in UI). If C1 is inside C2 for >= 90% of members but C1 has MORE occurrences (a sub-pattern used elsewhere too), keep both (the inner one is a better util candidate; rank C2 as "bigger copy-paste"). Class-level clone (many similar methods) subsumes the member method clusters; function-level subsumes window-level. Implementation: sort members by (file, offset) per cluster -> interval tree per file (size N log N) instead of the O(n*k) `contained` scan.

## 10. "Top N most valuable" mode
`saropa_scan clones --top 20 [--min-roi X] [--new-since main]`: output = ROI-sorted clusters after steps 7-9 + baseline filter; per item: one-line why ("14 copies, 9 files, 3 packages, 11 commits/yr, saves ~120 LOC"), suggested util name+signature (existing anti-unifier), risk tags, stable ID, first member to open. Selection by heap (O(C log N)); needs no full verification of the rest, so under a time budget run verification lazily in estimated-ROI order from the candidate stage (upper-bound ROI from bucket sizes) and stop when the N-th best exceeds the next candidate's upper bound (exact top-N, early termination).

## 11. Benchmarking plan
Corpora: (S) this repo; (M) flutter/packages (~700k LOC, many packages); (L) flutter/flutter + dart-lang/sdk (~3M LOC); (XL) synthetic: concatenate corpora x N with 5% mutation (token swap/insertion) to 10M+ LOC with planted clones of known size (ground truth for recall).
Metrics per run: wall time per phase, peak RSS (`/usr/bin/time -v`, `ProcessInfo.maxRss`), index bytes, #blocks, candidate pairs P, capped postings, verified pairs, clusters, `complete` flag. Scaling check: fit time vs LOC on 4 sizes, expect slope <= 1.2 on log-log; RSS slope ~0 beyond index window size.
Quality: (a) planted-clone recall at J=0.85/0.9/0.95 and Type-1/2/3 buckets, target >= 0.95 recall, precision >= 0.9 vs exhaustive all-pairs on S; (b) compare LSH-fallback vs exact pair counting on M (agreement on cluster membership); (c) noise: hand-label 200 clusters from M into {util candidate, boilerplate, intentional, false} - report precision@20/@50 of ROI ranking vs old score (goal: P@20 >= 0.7 vs ~0.3 est.); (d) ID stability: apply 50 random edits/commits series on L, measure % clusters keeping ID (>= 95% for edits touching <= 20% of members).
Incremental: touch 1 / 1% / 10% of files, time rescan vs cold (goal: 1% change <= 5% of cold; no-change run < 3 s at 10k files).
Degradation: set --budget to 10/25/50% of cold time, record recall of top-20 vs full (goal >= 0.8 at 25%).
Regression gate: keep a `benchmark/clones/` JSON baseline of the above in CI nightly, fail on >15% time or >25% RSS regression.

## 12. Suggested build order
1 shard format + content-hash incremental (biggest RSS win) -> 2 boilerplate/interest filters (biggest noise win, no index changes needed) -> 3 stable IDs + baseline -> 4 external-sort candidate gen + caps with reporting -> 5 ROI/top-N with git churn -> 6 LSH fallback + Type-3 windows -> 7 cross-package/external index.
