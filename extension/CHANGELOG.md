# Changelog

All notable changes to the Saropa Dart Scanner extension are documented here.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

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
