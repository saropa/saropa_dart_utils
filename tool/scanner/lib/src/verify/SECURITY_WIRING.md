# Security wiring needed in cli.dart / scan.dart / runner_adapters.dart

Execution is now opt-in. Defaults are safe (nothing runs), so callers must pass flags explicitly.

- `runEquivalence(c, allowExec: ...)` (wow/equivalence.dart) and `verifyEntries/verifyCatalog(allowExec: ..., trustRepoPackageConfig: ...)`
  default to `false`. Without `allowExec` equivalence returns `ran == false` and verification returns every entry as
  `unverifiable` ("execution disabled").
- `fix --verify-equivalence` and any `verify` verb in cli.dart / runner_adapters.dart: add `--allow-exec` (bool, default false)
  and pass it as `allowExec`. Print a warning that harness code is executed (scrubbed env, killed on timeout, no OS sandbox:
  network and filesystem are NOT isolated). Without the flag, print "re-run with --allow-exec".
- Optional `--trust-repo-package-config` -> `trustRepoPackageConfig` (verify only). Default false: the scanned repo's
  `.dart_tool/package_config.json` is never read.
- `verify_cli.dart` already exposes both flags (`--allow-exec`, `--trust-repo-package-config`).
- `fix`/`undo` in cli.dart need no new flags: `FixRunner.run` now refuses symlinked/escaping targets (reported in
  `FixResult.skipped`), `restoreJournal` throws `StateError` on hostile manifests (cli should print and exit non-zero).
  Surface `UnsafePathException` (a `FileSystemException`) from `writeJournal`/`atomicWrite` as an error, not a crash.
- Explicit file arguments in scan.dart: before reading a file argument that is a symlink leaving the root, call
  `safeProjectPath(root, path)` (fix/journal.dart) or skip it.
- discovery.dart (not owned): cap `.gitignore` size (e.g. 1 MB) before parsing; globs now go through the linear-time matcher
  automatically via `globToRegExp(...).hasMatch` (do not call `firstMatch`/`allMatches` on hot paths).
- clone_runner.dart has its own `globToRegExp` (clones/clone_runner.dart:24): replace with the one in config.dart.
