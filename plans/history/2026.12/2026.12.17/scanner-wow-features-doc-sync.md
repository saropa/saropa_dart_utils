# Scanner wow features doc sync

`plans/scanner/WOW_FEATURES.md` listed all ten wow features as not wired, with CLI flags that do not exist, although `group_wow.dart` registers ten subcommands. The doc was rewritten to describe the real invocations.

## Findings
- Feature 4 is only partly wired: no command calls `applyVerdict`.
- Nonexistent flags previously documented: `scan --impact`, `scan --cache`, `--format heatmap|sarif|github`, `helpers --fix`, `fix --verify-equivalence`.
- Intent-search claim disproved: the query `trim and null if empty` ranks `String.nullIfEmpty` first (score 2.21). A regression test was added in `tool/scanner/test/wow/intent_search_test.dart`.

## Heatmap structural check (open, untracked)
Checked on the generated HTML only; not viewed in a browser.
- 851 of 1327 leaves are unlabeled.
- 66 leaves are under 0.3% of their parent.
- Small top-level folders render as slivers.
- Dark mode themes only the body.
- Header count is 334 while the summary shows 299.
- Scan scope covered the repo root when given `lib`.

## Verification (tool/scanner)
- `dart test test/wow/intent_search_test.dart`: 5 passed, 0 failed.
- `dart analyze test/wow/intent_search_test.dart`: 0 issues.
- `--no-pub` is not accepted by `dart test` / `dart analyze` in this setup; runs were made without it.

## Status table verification (features 1, 2, 5, 8, 9)
Read against `wow_stats.dart`, `wow_ci.dart`, `wow_share.dart`, `wow_pr.dart`, `wow_watch.dart`, `group_wow.dart`.
- Feature 1: accurate. `computeAdoption`, `countUtilUsages`, `loadAdoptionTrend`, `appendAdoptionHistory` called; all listed options exist.
- Feature 2: corrected. `ci init` uses the command's own `ciWorkflowYaml`, not `githubWorkflowYaml`; no command calls `toSarif`. `createBaseline`, `gate`, `githubAnnotations` are called. Extra options `--json`, `--exe`, `--tool-dir` added to the cell.
- Feature 5: corrected. `share rank` calls `rankShares`, not `rankCandidates`.
- Feature 8: accurate. `buildPrDescription`, `buildChangelogEntry`, `totalImpact` called; options exist.
- Feature 9: corrected. `watch` drives `IncrementalCache` directly; `watchLoop` and `scanIncremental` are not called by any command.
- Sections 2 and 9 of the doc adjusted to match.

## Independent re-run (tool/scanner, free RAM 3.4 GB)
- `dart test test/wow/intent_search_test.dart`: 5 passed, 0 failed.
- `dart analyze test/wow/intent_search_test.dart`: 0 issues.

## Heatmap bug files
- `bugs/BUG-047-scanner-heatmap-ignores-path-argument.md`: `readSources(projectDartFiles(root, ...))` in `wow_heatmap.dart` ignores the target path.
- `bugs/BUG-048-scanner-heatmap-replaceable-count-mismatch.md`: header counts distinct LOC (`root.replaceable`); summary counts findings. Different units.
- `bugs/BUG-049-scanner-heatmap-layout-slivers-and-dark-mode.md`: slice-and-dice slivers, unlabeled leaves, dark mode on body only. Layout never viewed in a browser.

## Commits
- 312f2a1
- 728d174
