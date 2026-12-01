# 14 - Explain and debug modes

Principle: **replay, don't record.** The hot path stays untouched. Every answer is produced by
re-running one file / one cluster with tracing on, from the same inputs, via public APIs. The only
always-on cost is a small amount of *provenance metadata* that cannot be recomputed (config layer
sources, cache decisions, exclusion reasons). Prototype: `tool/scanner/lib/src/explain/` (6 tests green).

## 1. Per-layer recording requirements
| Layer | Always-on (cheap) | Replay-only (on demand) |
|---|---|---|
| discovery | per skipped file: `reason` + responsible glob/rule index (one string per skip, only for skipped files) | - |
| config | each merged key keeps `Sourced(value, file:line)`; written once at startup | - |
| normalize | nothing | token list + offsets (`normalizeSource` is deterministic) |
| match | nothing | `findMatches` + aligner; captures already returned in `TokenMatch.captures` |
| scoring | **Gap 1:** confidence is a bare catalog float; any future adjustment (hole kinds, receiver type) must return `List<(String why,double delta)>` alongside the value, not just the double | recompute |
| fix/verify | **Gap 2:** `Fix.safety` is a bare string; verification must attach an `evidence` list (`analyzer-clean`, `types-resolved`, `import-present`, `tests-ran`) and the tier rule that fired | re-run verifier on the one fix |
| clones | stable cluster id = hash of sorted member `exactHash`es (**Gap 3**: ids must survive re-runs) | LCS alignment of two blocks |
| cache | per-run counters hit/miss/stale + reason for each invalidation | - |
Cost bound: all always-on items are O(files) strings or O(config keys); none per token.

## 2. `explain <file>:<line>` (prototype: `explainAt`)
Output stages, in order: `normalise` (tokens the matcher saw) -> `match` (pattern, token range) ->
`holes` (`$1 = s`) -> `guard` (ignoreRules, severity off, minConfidence, suppression comment,
boundary check, overlap resolution loss) -> `confidence` -> `safety` -> `verify`.
Dropped matches are shown as `(DROPPED)` with the guard that killed them, so "why is this NOT
reported although a rule matches" is answered by the same command. Guards are evaluated in the order
`scanSource` applies them; the replay cross-checks against `scanSource`'s real output so drift between
explain and scan is detected (explain says "lost overlap resolution" only if scan really dropped it).
`--json` emits `{stage,text}` steps for the webview.

## 3. `why-not <rule> <file>:<line>` (prototype: `nearestMiss`, `closestRules`)
Backtracking aligner mirroring token_matcher hole semantics, recording the deepest pattern index
reached. Starts at every token within +-1 line. Reports: `% aligned`, pattern token k/N, expected vs
found, reason in {token, hole, literal, end-of-file, boundary, matches}. `boundary` = pattern fully
aligns but `findMatches` rejected it (token before/after not in allowed set). Without a rule id,
`closestRules` ranks all token rules by alignment (top 3) = "did you mean". Regex rules: report the
regex and `RegExp.firstMatch` on the line only. Limits: aligner duplicates ~60 lines of private matcher
logic (**Wiring ask:** match/ should expose `traceMatch(unit, pat, start) -> MatchTrace`; then delete
the duplicate and the divergence risk).

## 4. `explain-cluster <id>` (prototype: `alignTokens`, `ClusterAlignment`)
LCS between each member and the first block (O(n*m), one cluster only). Per differing token the cause
is classed: identifier / literal / operator / structure / extra (insert/delete). Prints:
`similarity 83.3% = 2*25/(30+30); 5 differing tokens (3 literal, 1 operator, 1 extra)` - i.e. the
exact arithmetic behind "why only 83%". `inferredHoles` groups literal/identifier pairs as parameter
candidates (`100 -> 200`), matching anti_unifier's parameters. Assurance ladder printed last, each
rung with pass/fail and evidence: exact-hash equal -> struct-hash equal -> winnow overlap % ->
alignment >= threshold -> holes all scalar -> anti-unified body compiles -> analyzer clean after
rewrite. Near-miss clusters also show which winnowing fingerprints were shared (count, k, w).

## 5. `doctor`
Sections, each `ok|warn|fail` + one-line fix hint, JSON mirror for the extension:
SDK (Dart version vs pubspec constraint), package_config (found? path; stale vs pubspec.lock),
catalog (version, location, source = bundled/user/generated, entry + matchable counts, parse errors),
merged config (table: key, value, **source file:line** via `mergeWithProvenance`), excludes (per
path: `excludingGlob` names the first matching glob; `doctor --why-skipped <path>`), low-priority
classification (which pattern marked a file generated/test/example), cache (size, entries, hit rate
last run, schema version, "would rebuild because ..."), versions (scanner, extension, saropa_dart_utils
in the target's pubspec.lock vs catalog's targeted version -> warn on skew, since fixes import it).
`why-skipped` answers "why was this file skipped" without a scan: replays discovery for one path.

## 6. `--trace` / `--debug-rule <id>`
`--trace` writes run.log verbosity `trace`; `--debug-rule X` implies replay for rule X only: for each
file passing the anchor prefilter, print the aligner result (nearest miss) even when nothing matched,
so authors see where their pattern diverges across the whole project. Anchor prefilter stats are
reported ("rule X skipped N files by anchors; first anchor `toUpperCase` absent"), the most common
cause of silent non-matches. Output goes to stderr/run.log, never stdout JSON.

## 7. Playground (`saropa_scan play`, extension webview)
Input: pattern + replacement + sample source (stdin, file, or webview panes). Loop: compile pattern
(show tokens and holes, compile failure with reason: `<6 tokens`), run `findMatches`, show captures,
rendered replacement via `applyTemplate`, nearest miss for non-matches, and a diff of the fix. CLI
mode is a watch loop re-reading a `.play.yaml` (pattern/replacement/samples with `expect: match|nomatch`)
- the same file doubles as a catalog rule test fixture. Webview = thin client over `play --json`
(one process, stdin JSON-lines), highlighting token ranges by offset. No new engine: it composes
`CompiledPattern.compile` + `findMatches` + `explainAt` + `nearestMiss`.

## 8. run.log structure (JSONL, `.saropa_scan/run.log`, rotated to 5 x 1 MB)
Line = `{"t":ms,"ev":...,...}` (`runLogLine`). Events: `run.start` (argv, versions, config hash, cwd),
`config.layer` (source, keys), `discover.summary` (found, excluded by glob counts, low-priority counts),
`discover.skip` (path, reason, glob; **only at --trace**), `phase.start/end` (name, ms, files),
`cache.stats`, `rule.stats` (id, prefilter-skips, matches, dropped by guard kind; aggregated per rule,
not per match), `file.error` (path, parse errors), `verify.result` (finding fingerprint, tier,
evidence), `run.end` (exit code, counts, wall ms). Default level logs summaries (~tens of lines);
`--trace` adds per-file/per-skip lines. Per-token events are never logged. Secrets/paths: paths relative
to root; absolute only in `run.start`.

## 9. Rollout and open asks
1. Wire `explain`, `why-not`, `doctor` first (highest support value, zero hot-path risk).
2. Needed from others: stable cluster ids (clones); `traceMatch` (match); config layers with source
   line (config); verification evidence list (verify); `FileUnit.tokens` access (clones).
3. Tests: explain output is golden-tested against `scanSource` results so drift fails CI.
See `lib/src/explain/WIRING.md` for call sites.
