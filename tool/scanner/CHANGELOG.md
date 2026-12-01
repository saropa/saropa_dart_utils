# Changelog

All notable changes to `saropa_scan` are documented here.
Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versioning: [SemVer](https://semver.org/).

## [Unreleased]

## [0.1.0] - 2026-12-01

### Added
- CLI `saropa_scan` with commands `scan`, `fix`, `dupes`, `catalog`, `init`; exit codes 0 clean, 1 findings at/above `--fail-on`, 2 tool error.
- `scan` output formats: text, json, jsonl, sarif, md, html; `--min-confidence`, `--changed-since`, `--baseline` / `--write-baseline`, `--fail-on`, `--low-priority`.
- Util catalog (`assets/catalog`): generated reference entries from `saropa_dart_utils` plus hand-written `tokens`/`regex` seed rules with safety tiers (`safe`, `review`, `unsafe`).
- `fix` with `--safety`, `--dry-run`, `--rule`, import insertion, run journal and `--undo [--run-id]`.
- `dupes` clone detection (`--min-statements`, `--min-occurrences`, `--similarity`).
- `saropa_scan.yaml` config (include/exclude, severities, ignore, minConfidence, failOn, lowPriority, extra catalog dirs) and `init` starter file.
- Suppression comments `// saropa_scan:ignore` and `// saropa_scan:ignore-file`.
- Low-priority mode for tests, examples and tooling.
- Per-project log under `.saropa_scan/` (`last_run.json`, `run.log`, `history/`).
- CI workflows for the package and the VS Code extension.
