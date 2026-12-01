# 09 - saropa_scan performance investigation

Measured 2026-12-01, Dart 3.9.4, analyzer 85.0.0, AOT exe unless stated. Private copy of tool/scanner
(no repo code edited). Prototype patch: `$S/perf_prototype.patch` (lib only, +205 lines), harness `$S/pkg_perf/bench/`,
`S=/tmp/claude-0/-home-user-saropa-dart-utils/14bed94a-6c3c-51de-8f07-b9a85b4a63ba/scratchpad`.

**Box caveat.** The sandbox gives ~1 effective core (python spin test: 1/2/4/8 procs = 0.19/0.27/0.48/0.95 s wall) and
load average 7-20 from other agents. Wall time and in-process Stopwatch values are inflated 2-3x and noisy; **user CPU
(`getrusage`) is the metric used for before/after**. Stopwatch tables are for relative shares only.

## 1. Headline (scan, `-j 1 --no-cache --no-log`, user CPU seconds, output byte-identical via `cmp`)
| corpus | files | baseline | optimised | speedup |
|---|---|---|---|---|
| saropa_dart_utils/lib | 479 | 7.43 | 0.24 | 31x |
| saropa_drift_advisor | 106 (1.6 MB) | 10.74 | 0.27 | 40x |
| saropa_lints | 3731 (25 MB) | 95.16 | 3.58 | 26.6x |
Max RSS 48 / 49 / 77 MB (flat, no leak; 8 workers: 90 MB). Findings: 131 / - / 452 in-proc counts identical.

## 2. Profile (baseline, lib, 479 files, 1.49 MB, 129k canon tokens; Stopwatch ms, inflated)
| stage | ms | share |
|---|---|---|
| file read | 33 | 0.1% |
| SHA-1 content hash | 28 (lints: 200-600 for 25 MB, ~85 MB/s pure Dart) | 0.1% |
| utf8 decode | 26 | 0.1% |
| prefilter `mayMatch` (substring indexOf x 178 rules) | 449 (lints 7600-17900) | 1.8% |
| lex only (`fe.scanString`) | 18 (75 MB/s) | - |
| `parseString` only | 203 (7-12 MB/s) | - |
| `normalizeSource` (parse+visitor+canon tokens) | 259 | 1% |
| rule matching `findMatches` (171 token rules) | 19180 | **77%** |
| scanSource all files (norm + rules + findings) | 24855 | 100% |
Startup: catalog load 7-24 ms, pattern compile 3-13 ms (each worker repeats it). Report JSON (494 KB lints) not measurable
separately (end-to-end CLI CPU 0.24 s on lib). Clone pass `dupes`: lib 0.14 s, lints (1418 files) 1.7 s CPU, 178-210 MB RSS.
- Rule matching: 869 ns per (token x rule) under load (~370 ns idle). 102 of 171 rules begin with a hole (`$1.foo(...)`);
  they cost 17.0 s of 19.2 s. Root cause: per-token `RegExp.firstMatch` for hole detection, `RegExp(r'^[0-9]')`
  constructed per call, `substring` capture before checking the next literal, and **no per-rule gate in scanSource**
  (the file-level `mayMatch` only decides whether to parse; once a file passes, all 171 rules run on all its tokens).
- Per-file cost is heavy tailed: parse median 57-279 us, p90 0.3-1 ms, p99 4-16 ms, max 19-73 ms; 50% of parse time is
  in 13 files (2.7%) lib / 43 files (1.2%) lints. No single pathological file dominates; the worst are 150-190 KB rule files.
- GC (JIT, lints): 68 scavenges 145 ms + 16 mark-sweeps 85 ms = ~3% of run. Not a bottleneck.
- Catalog scaling, 120 lib files, `scanSource` ms (synthetic rules cloned from real ones; `bench/scale.dart`):
  | rules | base, anchors present | base, absent | opt present | opt absent |
  |---|---|---|---|---|
  | 50 | 1722 | 1335 | 37 | 27 |
  | 200 | 6152 | 4484 | 83 | 33 |
  | 1000 | 16247 | 22057 | 101 | 70 |
  Baseline is linear in rules (~0.15 ms per rule-file); optimised is near flat (gate is O(rules) set/position lookups).
- AOT vs JIT: AOT help 10 ms / 12 MB. `dart run` help **8.6 s / 565 MB** (analyzer front-end compile each time);
  JIT full scan lib 10.9 s vs AOT 0.28 s. AOT compile 10.6 s, exe 9.5 MB. Ship/benchmark the AOT exe only.
- Isolate scaling: cannot be measured here (1 core). Overhead measured instead (lints, opt, user CPU):
  j1 3.56-3.90, j2 3.54-3.84, j4 3.77-3.91, j8 3.82-4.00 (+7-12%), RSS 77 -> 81-90 MB; wall flat. Batching/dispatch is
  cheap; real scaling must be verified on a >=4 core runner (protocol below).

## 3. Bottleneck ranking (baseline)
1. Un-gated rule matching (77-99% of CPU; hole-first rules 88% of that).
2. Substring prefilter, cost grows with bytes x rules (2% on lib, ~25% on lints at 25 MB); also weaker (rejects 78% vs 82%).
3. Parse + canonicalisation (1-3% baseline, ~35% after fixes: 1.1-1.4 s of 3.6 s on lints; only 655/3731 files reach it).
4. SHA-1 of every file (~5% after fixes) - needed only for the cache; stat(size,mtime) could skip it.
5. File IO, utf8, JSON, startup, GC: each <2%.

## 4. Prototyped optimisations (all in `lib/src/match`, `perf_prototype.patch`; verified identical output on 3 corpora)
| # | change | measured effect |
|---|---|---|
| A | **Rule-level anchor gate** in `scanSource`: per file, record positions of vocabulary tokens (all rule anchors; length/first-char mask avoids hashing); run a token rule only if its anchors occur in order (binary search). Reuses existing `_anchors`; sound because anchors are verbatim canon tokens. | lib scanSource 24855 -> 698 ms (35x); this alone is the 7.4 -> ~0.3 s CPU win. Ordered (vs set) gate: lints 3.87 -> 3.58 s |
| B | **Hole/ident micro-opts** in `token_matcher.dart`: precomputed `holes[]`, code-unit `_isIdent/_startsDigit` instead of RegExps, look-ahead on next literal before capturing. | raw `findMatches` 8.1 -> 1.75 s (4.6x) with no gate; look-ahead part alone not measurable |
| C | **Token-only prefilter** `mayMatchTokens` (lex with `fe.scanString`, keep only vocabulary lexemes, same anchor test) + required-literal check before regex rules (`.substring`, `DateTime(` ...). | prefilter lints 7.6-17.9 s -> 0.5-0.65 s (12-27x); lib 449 -> 30-115 ms; rejects 3076/3731 (82%) and 199/479 vs 2898 / 143 |
Not worth it: reusing the parse across scan+clones+metrics. `parseString` is 0.14-0.2 s per 1.5 MB (~10% of optimised scan on
lints), so a shared parse saves ~1 s per extra analysis on a 25 MB repo, not 10x. Do it for hygiene (section 5), not for speed.
Next candidates (unmeasured): head-token index for the 3000 rule runs/655 files still reaching matching (2.3 s of 3.6 s);
inverted anchor->rules index to make the gate O(tokens); stat-based cache check to skip SHA-1.
Gotchas found: `fe.scanString` **throws** on some non-ASCII identifiers (lints contains one) - prefilter must `catch` and
fall back to "may match" (done; without it the run exits 2). `_fe_analyzer_shared/src/scanner` is an internal import: add it
to pubspec pinned to the analyzer's version, or vendor a ~100-line lexer. Never run `dupes`/`fix` against read-only
corpora: they write `.saropa_scan/` into the project root (I reverted one such stray write in this repo).

## 5. Recommended architecture: single-parse `FileFacts` pipeline
```
discover -> stat(size,mtime) -> cache hit? -> done
miss: read bytes -> FileFacts (lazy, immutable, per file, built inside the worker isolate)
  .bytes/.source/.hash(lazy) / .lineStarts
  .vocab   : Map<lexeme, List<int>> from ONE fe lex pass (token-only; ~75 MB/s)
  .unit    : parseString result (lazy; only when some analysis passes its token gate)
  .canon   : NormalizedUnit (tokens, statements)    <- shared by matcher, clones, metrics, dead-code
analyses = [CatalogMatcher, CloneExtractor, Metrics, ...] each declares `requires(FileFacts) -> bool` (token gate)
  and `run(FileFacts) -> compact result`; results are plain lists/ints (cheap isolate transfer), merged on main.
```
Rules: (1) lex once, gate every analysis on the vocab before any parse; (2) parse at most once, canonicalise at most once;
(3) workers own catalog compile and hold no cross-file state; (4) cache key = (size, mtime, then hash only on change) x
catalog hash x config hash; per-analysis cache slots so `dupes` and `scan` do not invalidate each other; (5) rule
registry builds the inverted anchor->rules index at startup so per-file gate cost is O(tokens), not O(rules); (6) one
shared batch dispatcher (current batch = 8-64 files is fine, ~0 overhead).

## 6. CI benchmark protocol
Build: `cd tool/scanner && dart pub get && dart compile exe bin/saropa_scan.dart -o out/scan` (never `dart run`).
Corpus: pin commits of saropa_lints, saropa_drift_advisor, saropa_dart_utils/lib (or a vendored 500-file fixture).
```
python3 tm.py ./out/scan scan <corpus> --no-cache --no-log --progress none -j 1 -f json -o out/r.json   # tm.py: wall, user, sys, maxrss via getrusage
```
- Metric = median user CPU of 5 runs (discard first); also record maxrss and `findings` count. Fail on >25% CPU regression
  vs stored baseline per corpus or >30% maxrss growth. Wall time is informational only on shared runners.
- Correctness gate: `cmp` the JSON against the committed golden for each corpus (optimisations must be output-identical).
- Catalog scaling: `dart compile exe bench/scale.dart; ./scale <dir> 120`; fail if the 1000-rule time exceeds 3x the 50-rule time.
- Phase profile: `dart compile exe bench/phase.dart; ./phase <dir>` (prints stage ms, per-file parse percentiles, prefilter reject
  rate); rules: `bench/rules.dart` prints per-rule ms. Track reject rate (>=75% on lints) so a gate regression is visible.
- Parallel scaling (>=4-core runner only): run `-j 1,2,4,8`, report speedup = cpu_j1 / wall_jN and CPU overhead = cpu_jN / cpu_j1
  (target >=2.5x at j4, overhead <15%). Warm-cache run (no `--no-cache`, second invocation) must parse 0 files and finish <0.2 s on lints.
- Startup: `./out/scan scan --help` must stay <50 ms and <30 MB.
Raw artifacts: `$S/pkg_perf/out/*.json` (identical outputs), `$S/pkg_perf/out/base_lints.time` (95.16 s baseline).
