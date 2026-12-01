# 18. Test suite health

Problem: the full scanner suite (~2,200 tests) took 9m17s at `-j 1` (554 s of test time) and was OOM-killed (exit 137) when run beside other heavy processes.

## Profile (before, `-j 1`)
Top files: provenance/git_test 149 s (one test, 107 s: real git, many files), ci_hooks 57 s, cli_core 38 s (EPIPE test 22 s), e2e 33 s, assure 31 s, large_projects 25 s (SIGTERM 14 s, 5k bench), clones 18 s (5k tree 17 s), exec_security 18 s, verify* ~40 s. About 85 percent of time is in process-spawning (`dart`, `git`) or large-tree tests. Peak single-process RSS: ~1.2 GB (analyzer-heavy tests plus child dart).

## Changes
- `dart_test.yaml`: tags slow/exec/git/network/memory registered with timeouts and a default `skip`, so `dart test` is the fast suite; presets `all` (run_skipped, `-j 1`) and `ci` (run_skipped, 2 jobs); default concurrency 2.
- Whole-file tags on ~22 files (git, assure, verify, e2e, CLI-spawning suites, governor lock); per-test `slow` on the clones 5k benchmark and the near-miss pair test.
- `tool/test_all.sh|.ps1`, `test/README.md`.

## Results
Fast suite (`dart test`): 44 s wall at `-j 2` (was 9m17s), peak single-process RSS ~510-580 MB (was ~1.2 GB). Full (`-P all`, `-j 1`): 437 s wall, peak RSS 1175 MB; the full run is dominated by the git and verify suites.

## Open items (not fixed here)
- `cli_core/catalog_embed_test` fails: embedded catalog stale; run `dart run tool/gen_embed.dart` once other agents finish editing `assets/catalog`.
- `security2/recheck_test` S2-1: `git diff --output=FILE` overwrote a file (real security regression in `--changed-since`).
- `governor/system_test` renice test fails when the suite itself runs under `nice` (reads own nice value); passes un-niced.
- `dupes_defaults`, `libmatch/ulf_candidates` failed intermittently or after concurrent edits by other agents; they pass in isolation.
- Remaining peak RSS exceeds 400 MB because analyzer-based tests hold large ASTs; use `-j 1`.
- Extension: `extension/vitest.config.mts` sets no `pool`, `maxWorkers` or timeouts (vitest defaults to CPU-count workers); recommend `poolOptions.threads.maxThreads: 2` and `testTimeout`.
