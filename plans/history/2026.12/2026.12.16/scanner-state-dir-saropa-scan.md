# Scanner state dir moved to `.saropa/scan`

The scanner's per-project state directory moved from `.saropa_scan` to `.saropa/scan`, with an automatic one-time migration in both the Dart CLI and the VS Code extension. A review of range 7584493..HEAD found three migration gaps (undo journal, manifest byte reads, rename race), which were fixed.

## Change
- `stateDirName` (`.saropa/scan`) in `tool/scanner/lib/src/state_dir.dart` is the single source of truth; the extension mirrors it in `extension/src/core/run-log.ts`.
- Governor records whether `.saropa` existed and removes it on release only when empty and newly created.
- `~/.saropa_scan/share_pepper` (user home) intentionally keeps its location; ignore/exclude lists still name the legacy dir.

## Migration behavior
- Legacy entry must be a real directory; symlinks/files are ignored. A symlinked or file `.saropa` aborts migration.
- New dir absent: whole-directory rename (link-skipping copy+delete if rename fails). Both present: only missing entries move; conflicts and links stay; legacy dir removed only when empty.
- Runs once per root per process; never throws.

## Review fixes
- `undoRoot`, `restoreJournal` (journal.dart) and `readRunBytes` (manifest.dart) bypassed `statePath`, so `fix --undo` as the first command after upgrade could not find legacy journals; each now calls `migrateLegacyState`.
- `_moveEntry` fallback (state_dir.dart) could overwrite a concurrent migrator's newer files after losing a rename race; it now returns when the destination already exists.

## Tests run (dart test, by path, tool/scanner)
- security2/state_migration_test.dart: 8 passed
- security2/state_gateway_test.dart: 5 passed
- fix/fix_runner_test.dart: 40 passed
- commands_wow/watch_stop_test.dart: 7 passed
- security3/state_attacks_test.dart: 33 passed, 9 failed (identical to pre-change baseline)
- security3/injection_paths_test.dart: 26 passed, 4 failed (identical to baseline)
- governor/lock_test, provenance/verify_test, fix_wiring_test: skipped by default (need `-P all`)
- dart analyze on the three edited files: info-level curly_braces lints only, pre-existing style.

## Unverified
- TypeScript extension not compiled or tested (extension/src/test/state-migration.test.ts not run).
- No new test covers the undo-after-upgrade or rename-race fixes.
- state_dir.dart is 374 lines (was 235 before the range), above the 200-line guideline.
- Skipped suites (process/git-spawning) not run.

## Hardening
- `state_dir.dart` split: constants and migration moved to `lib/src/state_migration.dart`, HMAC seal and user secret to `lib/src/state_integrity.dart`; `state_dir.dart` re-exports both so existing imports are unchanged. `stateDirName` remains defined once (state_migration.dart).
- Copy fallback made atomic: a directory is copied to a `<dest>.migrating-*` sibling and renamed into place; any failure deletes the temp copy, so a partial `.saropa/scan` never exists to block a retry. The source is deleted only after the rename succeeds.
- `_moveEntry` became public `moveEntry(from, to, {forceCopy})` so tests can reach the fallback; an existing destination is never overwritten.
- New tests in `test/security2/state_migration_test.dart`: undo-after-upgrade via `undoRoot`, `restoreJournal` and `readRunBytes` as the first call; rename-race fallback leaves an existing destination file or directory untouched; full directory copy leaves no temp sibling; failed copy leaves no destination and keeps the source.
- Stale temp sweep: `lib/src/state_sweep.dart` deletes `<name>.migrating-<digits>` real directories in `.saropa/` and `.saropa/scan/` older than 1 hour, once per root before the legacy check; links are skipped, never followed or deleted, and the sweep never throws. The marker is one constant shared with the copy code.
- Copy/move code split into `lib/src/state_move.dart` (`moveEntry` now returns whether it moved); `moveEntry` stays public for tests only (package:meta is not a dependency), documented as such.
- Four `curly_braces_in_flow_control_structures` lints in the state files fixed with braces; all single-line `if` statements in `state_dir.dart` and `state_integrity.dart` braced.
- One-time notice: `migrateLegacyState` returns true on a real move and arms `takeMigrationNotice()`; `runCli` prints `migrationNoticeText` to stderr once, never under `--no-log` or `--progress jsonl`. New tests in `test/security2/state_sweep_test.dart` (stale removed, fresh kept, look-alikes kept, symlink not followed, notice armed once, CLI stderr once with clean JSON stdout, silent on repeat and `--no-log`).
- Tests: state_sweep_test + state_migration_test + state_gateway_test pass; fix_runner_test, state_attacks_test and injection_paths_test show the same 13 baseline Windows failures before and after.
- Unverified: a failure injected midway through a copy (only an up-front failure is tested); TypeScript extension still not run.
