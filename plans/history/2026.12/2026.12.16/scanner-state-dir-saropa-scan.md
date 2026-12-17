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
