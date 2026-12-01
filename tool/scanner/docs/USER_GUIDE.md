# saropa_scan user guide

`saropa_scan` finds code that re-implements `saropa_dart_utils`, can rewrite it, and reports repeated code worth extracting.

## Install

From a checkout of this repo:

```
cd tool/scanner
dart pub get
dart run saropa_scan:saropa_scan --help
```

Or compile a binary: `dart compile exe bin/saropa_scan.dart -o saropa_scan`. The catalog is found relative to the package; for a copied binary set `SAROPA_SCAN_CATALOG=<dir>` or pass `--catalog-dir`. (Global activation / release binaries: see `plans/scanner/ROLLOUT.md`.)

## Quick start

```
saropa_scan init                 # writes saropa_scan.yaml, tip: gitignore .saropa_scan/
saropa_scan scan path/to/project
saropa_scan fix path/to/project --dry-run
saropa_scan fix path/to/project  # applies safe fixes
```

The project root is the nearest ancestor of the target containing `saropa_scan.yaml` or `pubspec.yaml`.

## CLI reference

`saropa_scan <command> [options]`. Every command accepts `-h/--help`. Exit codes: 0 clean, 1 findings at/above `--fail-on`, 2 tool error.

### scan [path]
| Option | Meaning |
|---|---|
| `-f, --format` | `text` (default), `json`, `jsonl`, `sarif`, `md`, `html` |
| `-o, --output` | write report to a file |
| `--min-confidence` | hide findings below 0-1 |
| `--changed-since <ref>` | only files changed since a git ref |
| `--baseline <file>` | ignore findings recorded in the baseline |
| `--write-baseline <file>` | record current findings |
| `--fail-on` | `info`, `warning`, `none` (default from config) |
| `--config <file>` | path to `saropa_scan.yaml` |
| `--low-priority` | `skip`, `low`, `normal` |
| `--catalog-dir <dir>` | override the catalog directory |
| `--no-log` | do not write `.saropa_scan/` |

### fix [path]
`--safety safe|review` (default `safe`), `--dry-run` (print diff only), `--rule <id>` (repeatable), `--undo`, `--run-id <id>`.

### dupes [path]
`--min-statements` (6), `--min-occurrences` (3), `--similarity` (0.85), `-f/--format` as for scan.

### catalog
`--refresh` regenerates `generated.json` from the library `lib/` (`--lib <dir>` if not auto-found), `--list` lists matchable rules, `--catalog-dir <dir>`.

### init [dir]
Writes `saropa_scan.yaml`; `--force` overwrites.

## Configuration: saropa_scan.yaml

Paths are relative to the file. Globs: `*` (no `/`), `**` (any), `?`.

| Key | Default | Meaning |
|---|---|---|
| `include` | all `.dart` under target | roots/globs to scan |
| `exclude` | built-ins plus yours | built-ins: `.dart_tool`, `build`, `.saropa_scan`, `*.g.dart`, `*.freezed.dart`, `*.mocks.dart`; your entries are added |
| `severities` | - | map `ruleId: info\|warning\|off` |
| `ignore` | `[]` | rule ids to disable |
| `minConfidence` | `0.0` | hide findings below |
| `failOn` | `info` | `info`, `warning`, `none` |
| `lowPriority` | tests, examples, benchmark, `tool/**` | globs for low-priority code |
| `lowPriorityMode` | `low` | `skip`, `low`, `normal` |
| `lowPriorityFactor` | `0.5` | confidence multiplier in `low` mode |
| `catalog` | `[]` | extra catalog directories (same JSON format) |

## Suppression

- `// saropa_scan:ignore <ruleId>[, <ruleId>]` on the finding's line or the line before. With no ids it suppresses all rules.
- `// saropa_scan:ignore-file <ruleId>` anywhere in a file suppresses for the whole file.

## Low-priority mode

Code matching `lowPriority` globs: `skip` = not scanned; `low` = reported as info, confidence scaled by `lowPriorityFactor`, fixes downgraded to review; `normal` = treated like other code. Override per run with `--low-priority`.

## Baselines

```
saropa_scan scan --write-baseline saropa_baseline.json   # adopt: record today's findings
saropa_scan scan --baseline saropa_baseline.json --fail-on warning   # CI: only new findings fail
```

## CI usage

```
- run: saropa_scan scan --format sarif -o saropa.sarif --baseline saropa_baseline.json --fail-on warning
- uses: github/codeql-action/upload-sarif@v3
  with: { sarif_file: saropa.sarif }
```
Use `--changed-since origin/main` on pull requests to scan only touched files.

## Fix and undo

1. `fix --dry-run` prints the unified diff and changes nothing.
2. `fix` applies fixes up to `--safety` (default `safe`; `review` also applies fixes needing human checking; `unsafe` fixes are never applied). Imports are added automatically.
3. The run prints a run id and files are journalled. `fix --undo` restores the latest run not yet undone; `fix --undo --run-id <id>` targets one.
4. Review the diff and run your tests; undo if needed.

Run artifacts live in `.saropa_scan/` (`last_run.json`, `run.log`, `history/<ts>.json`).
