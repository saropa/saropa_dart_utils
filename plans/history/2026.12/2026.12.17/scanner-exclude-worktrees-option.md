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

### Hardening (2026-12-17)
- `doctor`: `excludeWorktrees` is a regular known key (default row, file-layer value, display row with value and source) instead of an unknown-key exemption.
- `explain-cluster --root <dir>` loads the target project's config (previously the launch directory's) and re-applies CLI `--exclude`/`--exclude-from` globs, identified as the context excludes absent from the launch directory's file config. Runner commands have no `--config` option, so no config path is dropped.
- `directives_ordering` fixed in `diag_explain_cluster.dart`.
- explain-cluster test asserts exit 0 and that `lib/a.dart` is present (no silent "cluster not found"), normalizes separators, and a new test covers `--exclude` surviving `--root`.

### Tests
- `tool/scanner/test/robustness/exclude_worktrees_test.dart`: 10 of 10 pass.
- `tool/scanner/test/robustness/exclude_worktrees_commands_test.dart`: 7 of 7 pass; drives `runCli` for `dupes`, `libmatch`, `doctor`, `explain-cluster` (option on vs off against a fake linked worktree) and `scan` (flag with config unset, config true without flag, config false).
- Symlink test executes its assertion: symlink creation succeeds on this machine (verified separately), so it is not skipped.
- `dart analyze` on touched files: no errors; pre-existing infos/warnings only.

### Not verified
- Flag-only behavior of `dupes`, `libmatch`, `doctor`, `explain-cluster`: they have no `--exclude-worktrees` flag by design (config only).
- Symlink case on machines without symlink privileges (skips there).
- `test/commands_diag/diag_commands_test.dart` is tagged slow and was skipped, so the `explain-cluster` and `doctor` config-source changes are not regression-checked by it.
