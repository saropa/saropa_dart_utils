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

## Commits
- 312f2a1
- 728d174
