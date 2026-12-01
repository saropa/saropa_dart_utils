# Changelog

All notable changes to the Saropa Utils extension (formerly Saropa Dart Scanner) are documented here.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.2.0] - 2026-12-01 (unreleased)

The extension is now **Saropa Utils**, the companion of the `saropa_dart_utils` package: it finds where your code could use `saropa_dart_utils` and repeated code worth extracting, useful with or without the package. It has run once in a real VS Code 1.105 Extension Host (through `code-server`, trusted and untrusted workspace), but never in the desktop app, not on Windows or macOS, and its download flow and release pipeline are untested.

### Changed

- Renamed from "Saropa Dart Scanner": id `saropa.saropa-utils`, commands, views, context keys and settings now use the `saropaUtils.` prefix (matching the other Saropa extensions). Settings still written under `saropaScanner.*` are read as a fallback when the new key was never set (user settings only for machine-scoped keys). Old command ids are not aliased. CI uploads `saropa-utils.vsix`.
- Findings view has two peer groups, "saropa_dart_utils opportunities" first and "Repeated code" second; the default grouping is by util member ("nullIfEmpty - 14 places"), and the group-by choice applies to both
- Status bar shows both counts (`12 utils · 5 repeated`); the Report screen leads with "N opportunities to use saropa_dart_utils" and shows two peer sections
- "Find opportunities to use saropa_dart_utils" is the first command; "Find repeated code" is its peer; "Scan Workspace (both)" runs both
- Scan on save runs only the fast utils scan (repeated-code analysis is whole-project, so it is skipped on save for cost only; `scanOnSave.includeRepeatedCode` turns it on)
- `ScannerApi` (`apiVersion` 1) gains `getUtilsVersionInfo()`, and findings gain optional `needsUpgrade` and `root` (additive)

### Added

- Version sync: detects `saropa_dart_utils` in every pubspec (hosted, path, git, dev dependency, override, pub workspaces and melos) with the resolved version from `pubspec.lock`; compares with the version the scanner catalog was built for (`doctor --json`); the Report shows `saropa_dart_utils <version> (catalog built for <version>)`
- A notification with "Add saropa_dart_utils", "Upgrade to <version>", "Not now" and "Don't ask again for this workspace": at most once per session per workspace, trusted workspaces only; each action shows the exact `dart`/`flutter pub` command in a modal and runs it in a visible task terminal. Opt-in `versionCheck.pubDev` adds one cached daily pub.dev lookup; no network call otherwise, no telemetry
- Findings that need a newer `saropa_dart_utils` (field supplied by the scanner later; absence is tolerated) are marked "needs upgrade to >= x" and offer "Upgrade package then replace"
- Scanner discovery: `cli.path` setting, bundled platform binary, PATH, cached download, verified on-demand download (URL, size and SHA-256 shown; SHA-256 checked before the first run), `dart run` last; the CLI and its version appear in the Report and tooltip, with a warning outside the range derived from `scannerVersion`
- One scan at a time per window (save scans cancel, explicit commands queue); polite mode (`--priority low --jobs auto --lock wait` when supported); exit code 75 handled with a "waiting" notice and backoff; save scans wait while the machine is busy (load, free memory, Saropa Lints active); child processes are killed as a group on cancel or window close
- Settings: `cli.path`, `politeMode`, `scanOnSave.includeRepeatedCode`, `versionNudge.enabled`, `versionCheck.pubDev`

### Fixed

- Activation crashed in a real Extension Host (a variable used before it was declared); found by the first real-host run, fixed

### Security

- `changedSince` (and `fix.git`, `fix.commitPer`, `fix.comment`, `cli.path`) are machine-scoped so a repository cannot set them; `changedSince` must be a plain git ref (no leading `-`) and is passed as `--changed-since=<ref>`, exclude globs as `--exclude=<glob>`, and a file path that starts with `-` is prefixed with `./`

## [0.1.0] - 2026-12-01 (unreleased)

First version: shows code that `saropa_dart_utils` could replace, and repeated code worth sharing, right inside VS Code. It has not been tried in a live VS Code window yet.

### Added

- Findings view in the Explorer, groupable by rule, folder, kind or duplicate cluster
- Problems panel entries with quick fixes to replace code, replace all in a file or workspace (safe fixes only), or ignore a rule at that spot
- "Add to Exclude List" in the Explorer right-click menu, and "Edit Exclude List"
- Report screen with summary cards, filters, duplicate clusters, adoption trend and export to JSON, Markdown or CSV
- Progress notification and status bar item while a scan runs; scan on save for the saved file
- "Doctor" and "Explain This Finding" commands
- Limited support for untrusted workspaces: scanning stays off until the folder is trusted, and the scanner command settings can only be set in user settings
- A versioned API (`apiVersion` 1) for other Saropa extensions to read findings and start scans

<details>
<summary>Maintenance</summary>

- Settings: `command`, `scannerPath`, `minConfidence`, `safetyLevel`, `lowPriority.mode`, `lowPriority.globs`, `jobs`, `dupes.complexityWeight`, `fix.comment`, `fix.git`, `fix.commitPer`, `exclude`, `scanOnSave`, `scanOnSaveDebounceMs`, `changedSince`, `maxFiles`, `maxFindings`, `minFreeMemoryMb`
- Tooling: TypeScript, esbuild bundle, vitest unit tests (pure logic, no Dart needed), ESLint, `verify-nls` check that `package.json` and `package.nls.json` agree
- CI workflow `.github/workflows/extension.yml` builds, tests and uploads a VSIX
- The old Settings and Run screens were removed; the code in `src/config-screen/` is frozen and not wired to any command

</details>
