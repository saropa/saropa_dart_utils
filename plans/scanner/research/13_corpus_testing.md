# 13 - Corpus testing on real packages and the test pyramid

Status: research + prototype (`tool/scanner/corpus/`: README, fetch_corpus.dart, run_corpus.dart, corpus.yaml).
Measured 2026-12-01, Dart 3.9.4, 4 cores, compiled exe, `-j 1`, 4 packages in parallel, `--no-cache`.

## 1. Pyramid (bottom = cheapest, most numerous)

| Layer | What | Scanner-specific notes | Gate |
| --- | --- | --- | --- |
| Unit | normalizer, hasher, matcher, fix-edit, config | exists (`test/**`) | every PR |
| Golden | per-rule `fixtures/<rule>/{in.dart,expected.json,fixed.dart}` | one fixture per catalog rule incl. a "must NOT fire" case per FP found below | every PR |
| Property / fuzz | random Dart snippets: scan is total, deterministic, idempotent; `fix` output re-parses and re-scan yields 0 for that rule; `-j 1` == `-j N` | generate from AST mutations of corpus files (swap operands, wrap in `?.`, add `dynamic`) | PR (fast seed set), nightly (long) |
| Differential | (a) `-j 1` vs `-j N`; (b) cached vs `--no-cache`; (c) exe vs `dart run`; (d) fix applied then `dart analyze` error count must not rise; (e) equivalence harness (`wow/equivalence.dart`) executes before/after on sample inputs | (d) is the key safety net for auto-fix | PR (a-c), nightly (d,e) |
| Corpus / regression | this doc: 34 pinned packages; assert 0 crashes, 0 error events, per-rule counts within +-N of baseline, perf within budget | read-only, static | nightly + on catalog/rule change |
| Perf regression | s/kLOC on 3 fixed packages (collection, args, dio) vs stored baseline, fail at +25% | measured on dedicated runner, `-j 1` | nightly |
| Mutation testing of the scanner's tests | mutate matcher/normalizer/safety classifier (flip `<=`, drop a guard); a surviving mutant = missing test. Run on `lib/src/{match,normalize,fix,resolve}` only | no Dart tool is mature; a 60-line script applying regex mutants + `dart test` is enough to start | weekly |
| Extension tests | VS Code extension: `@vscode/test-electron` against a fixture workspace, JSONL progress protocol contract test (event order, monotonic `done`/`elapsedMs`), cancel -> exit 130 | protocol is already specified in README | PR (protocol), nightly (UI) |

## 2. CI plan with sharding

- PR job (<5 min): analyze, unit, golden, property (fixed seeds), differential a-c, corpus **smoke** = 5 small packages
  (`--only meta,path_provider,freezed_annotation,logger,uuid`).
- Nightly corpus: matrix of 4 shards, packages assigned by LOC with greedy bin-packing (LOC sorted, longest first;
  corpus.yaml order is irrelevant). Cache the fetched corpus keyed on `hashFiles('corpus/corpus.yaml')`
  (293 MB unpacked; archives are immutable on pub.dev so pins are reproducible). Each shard uploads `results.json`;
  a final job merges and diffs against `baseline.json` (per-rule counts, crash list, s/kLOC).
- Budget: current serial-equivalent cost is ~32 min scan CPU-wall for 539 kLOC => 4 shards ~ 10 min. Exclude
  `analyzer` (329 kLOC, ~20 min projected) from default; run it weekly as the stress package.
- Baseline policy: counts may move only with a PR touching rules/catalog; bump = regenerate baseline in that PR.
- Fetch from `https://pub.dev/api/archives/<name>-<ver>.tar.gz`; never run `pub get`/build_runner/tests in the corpus.
  Treat as untrusted: own dir per package, no execution (the runner only spawns the scanner).

## 3. Measured results (34 packages pinned, 33 run; analyzer skipped by `--max-kloc 100`)

- Crashes / timeouts / error events across 66 runs (scan + dupes): **0**. 2292 files, 539 kLOC.
- Scan wall time: **3.56 s/kLOC** aggregate under 4-way parallel load (range 0.9 meta ... 7.4 equatable; small
  packages are startup/resolve dominated). Single-process, idle: 2.3 s/kLOC (collection: 12.5 kLOC = 26 s; one
  2,084-line test file = 7 s wall, 3.2 s CPU). Wall time is ~2x CPU time even at `-j 1` => something blocks/waits
  per file (suspect synchronous IO or per-file analysis-context creation); worth profiling before scaling to 1M LOC
  repos. `-j 4` gave no speed-up on collection (31 s vs 29 s), so parallel scaling is also unproven.
- `dupes`: 6.4 s total for all 539 kLOC (12 ms/kLOC), 162 clone findings. Fast, but see bug 3 (does not report files).
- Scan findings: 392 (0.73/kLOC), 137 (35%) in tests/examples ("low priority"). Top rules: typed_data.toUint8List 34,
  num.isBetween 33, string.orEmpty 33, datetime.addDays 32, validation.guardArgument 29, list.isNotListNullOrEmpty 21,
  list.orEmpty 19, url.getQueryParameter 17, string.removeAll 16, list.addNotNull 11 (53 rules fired of ~1400).
  Densest: get_it/equatable low; yaml 3.4/kLOC, collection 2.2/kLOC, hive 1.7/kLOC.
- Parse failures: none reported, but see bug 2: syntax errors are not counted at all.

### Precision of 40 sampled findings (stratified over rules; 22 rules x up to 2)
Judged by reading snippet + proposed replacement. TP 30, uncertain 4, FP 6 => **75% strict, 85% lenient**.
Confidence is well calibrated: 5 of 6 FPs have confidence < 0.4 (0.2-0.375); 0 clear FPs among 22 findings >= 0.5.
FPs (add as golden "must not fire" cases):
1. string.orEmpty on `value?.toString() ?? ''` -> `value?.toString().orEmpty()`: `?.` short-circuits the whole
   chain, result stays null (provider test/null_safe/context_test.dart:194). Same flaw: map.orEmpty on
   `a?.globalOptions ?? {}` (build_runner build_phase_creator.dart:80).
2. list.addNotNull on `if (v != null) _outputSink.add(v)`: receiver is a Sink, not a List (rxdart map_not_null.dart:12).
3. num.sum on `fold(0, (dynamic x, y) => x + y)`: dynamic elements, `.sum` would not type-check (collection test:119).
4. list.orDefault(null) for `input.isEmpty ? null : input`: null fallback does not type-check (json_serializable test input:166).
5. iterable.dropLast for `s.sublist(0, s.length - 1)`: changes List to Iterable (fpdart example/state1.dart:14).
Uncertain: string.getEverythingBefore vs `substring(0, indexOf(..))` (differs when absent; throws vs whole string),
percentageOf (div-by-zero guard changes behaviour), isNotListNullOrEmpty on a possibly-Set receiver, in-place sortBy hint.
Also noted: uuid package itself is told to use `UuidUtils.isUUID`/`generateUuidV4` (correct match, useless advice;
add a "package is the implementation of the catalog entry" suppression).

## 4. Bug list (repros use `$B` = compiled exe, `$C` = assets/catalog)

1. **Unhandled exception on closed stdout** (crash): `$B scan <dir> --catalog-dir $C --format json | head -c 0`
   -> `Unhandled exception: FileSystemException: writeFrom failed ... Broken pipe` from `cli.dart:283` (`_scan`
   writes the report with `stdout.write`). Fix: catch `FileSystemException` EPIPE around report output, exit 0/141.
2. **Syntax errors are invisible**: `void main( {` + `var s = v?.toString() ?? "";` in a file yields findings
   (and fixable edits) with `errors: 0`; no parse-error count or warning, so `fix` can edit a file that does not
   compile. Invalid UTF-8 is warned, syntax errors are not. Fix: count `ParseResult.errors`, add to `errors`/warnings,
   and make `fix` skip files with parse errors.
3. **`dupes` is not read-only**: no `--no-log`; it writes `.saropa_scan/{history,last_run.json,run.log}` into the
   scanned root (33 corpus dirs polluted). Also `dupes` JSON reports `filesScanned: 0` always.
4. **Compiled exe cannot find its catalog** without `--catalog-dir`: default is `<exe>/../assets/catalog`, so
   `dart compile exe` output elsewhere exits 2 ("Catalog is empty or not found"). Ship catalog next to exe or embed it.
5. Perf: wall ~2x CPU at `-j 1` and no `-j` scaling (see section 3); `dupes` rejects `--catalog-dir` (inconsistent flags
   across subcommands).

## 5. Next steps
Commit `baseline.json` after first CI run; add golden cases for FPs 1-5; add EPIPE test (spawn exe, close stdout);
profile one file with `dart --observe`/`perf` to find the idle half of wall time; add `--only` smoke list to PR CI.
