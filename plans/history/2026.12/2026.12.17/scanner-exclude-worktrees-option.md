# Scanner: opt-in exclusion of git worktrees

The scanner walked nested git worktrees under the scan root, so duplicate checkouts produced repeated findings and inflated counts. An opt-in `excludeWorktrees` preference (default off) now skips them.

## Finish Report (2026-12-17)

### Change
- `excludeWorktrees` bool in `saropa_scan.yaml` (`ScanConfig`), plus `scan --exclude-worktrees` (can only turn the option on).
- `discovery.dart`: `isLinkedWorktree` treats a child directory as a linked worktree when its `.git` (symlinks followed) is a file whose `gitdir:` line ends in `/worktrees/<name>` and does not contain `/modules/`. Backslashes are normalized. The scan root and explicit start paths are never excluded.
- Config value passed to every `walkDartFiles` caller: `scan`, `dupes` (2 walks), `libmatch/runner`, `doctor` (2 walks), `explain-cluster`, `wow_support` (2 walks). Only `scan` has the CLI flag.
- Docs: `tool/scanner/docs/USER_GUIDE.md`, `CHANGELOG.md` (2.4.0, `### Internal`).

### Review findings fixed
- Submodule inside a linked worktree (`.git/worktrees/wt/modules/sub`) and submodule named `worktrees/foo` were misdetected as worktrees; detection anchored.
- Non-`scan` walkers ignored the option; wired.
- Changelog bullet was inside a fenced block; moved.
- `.git` symlink not recognized; links followed.

### Tests
- `tool/scanner/test/robustness/exclude_worktrees_test.dart`: 10 of 10 pass (`dart test` on that file only).
- `dart analyze` on touched files: pre-existing infos/warnings only.

### Not verified
- No end-to-end test of `dupes`, `libmatch`, `doctor`, `explain-cluster` with the option.
- `--exclude-worktrees` CLI flag untested.
- Symlink test passes or skips when symlink creation fails; which occurred is unconfirmed.
