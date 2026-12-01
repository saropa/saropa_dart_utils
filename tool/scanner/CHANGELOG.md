# Changelog

All notable changes to `saropa_scan` are documented here.
Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versioning: [SemVer](https://semver.org/).

## [Unreleased]

## [0.1.0] - 2026-12-01

First version. `saropa_scan` finds code in a Dart or Flutter project that re-implements `saropa_dart_utils`, rewrites it with undo, and reports repeated code. It is pre-release software: the parts listed under "Experimental" have been built and tested but not used on real projects at scale.

### Added

- Command line tool `saropa_scan` (run from source with `dart run`, or compiled to one executable that carries its own copy of the rule catalog). Exit codes: 0 clean, 1 findings at or above `--fail-on`, 2 error, 130 / 143 interrupted.
- `scan`: reports replaceable code as text, JSON, JSONL, SARIF, Markdown or HTML. Findings below 0.5 confidence are hidden by default and counted (`--all` shows them, `--min-confidence` sets your own threshold). Options for baselines (`--baseline`, `--write-baseline`), `--changed-since`, `--files` / `--files-from`, `--fail-on`, `--config` and `--low-priority skip|low|normal`.
- A rule catalog of 525 matchable patterns across 252 rule ids (strings, dates, numbers, lists, maps, iterables and more), plus about 990 generated reference entries describing the library's public members. Matching ignores spacing, comments and local names; rules can carry guards (`noNullAwareInReceiver`, `receiverIsPlainIdentifier`, `holeIsSideEffectFree`, `sameTextHoles`). Matching is syntactic.
- Safety tiers `safe`, `review` and `unsafe`, and a strict verification policy: the catalog loader keeps a rule `safe` only when `verification.json` (produced by `catalog --verify --allow-exec`) proves it equivalent to the original; unverified rules are applied as `review` with the reason in their notes.
- `fix`: applies rewrites with `--safety safe|review`, `--dry-run`, `--rule`, `--limit`; adds imports; journals every run so `fix --undo [--run-id]` restores the files; refuses symlinked or out-of-tree targets. Each fixed site gets a short comment by default (`--comment off|brief|full`, removable with `comments strip`).
- Provenance and git: optional commits per rule, cluster or run on a new branch, with `Saropa-Scan-*` trailers, notes and signing options; a manifest of file hashes per run; `verify-provenance` and `revert`.
- `dupes`: finds repeated code (clone detection) with `--min-statements`, `--min-occurrences` and `--similarity`, suggests a helper signature, and explains clusters with `explain-cluster`.
- `scan --resolve`: asks the Dart analyzer for receiver types to drop false matches (needs `dart pub get` in the target).
- Diagnostics: `explain`, `why-not`, `doctor` (including `--why-skipped`).
- Project health and workflow commands: `stats` (adoption score, trend, badge), `heatmap`, `helpers`, `search`, `pr-description`, `share export|rank` (anonymous hash-only summaries; nothing is uploaded), `ci init|check`, `hooks install|uninstall`, `watch`, `verify-equivalence`.
- Configuration file `saropa_scan.yaml` (`include`, `exclude`, `severities`, `ignore`, `minConfidence`, `failOn`, `lowPriority*`, `catalog`, `provenance`), `init` and `exclude list|add|remove`; suppression comments `// saropa_scan:ignore` and `// saropa_scan:ignore-file`.
- Large projects: per-file cache, parallel isolates (`--jobs`), `.gitignore` support, `--exclude` / `--exclude-from`, and `--progress jsonl` events on stderr.
- Low-priority handling for tests, examples and tooling (`skip`, `low`, `normal`).
- Catalog tooling: `catalog --list`, `--refresh`, `--embed`, `--verify`; `SAROPA_SCAN_CATALOG` and `--catalog-dir` to use another catalog.
- Demo project (`demo/`), clone-detector benchmark (`bench/`), corpus runner over pinned pub.dev packages (`corpus/`), and CI workflows for the package (analyze, test, executables for Linux, macOS and Windows) and the VS Code extension.

### Security

- Nothing is executed unless you pass `--allow-exec` (`catalog --verify`, `verify-equivalence`). Executed harnesses run in a child process with a scrubbed environment, output limits and a timeout, but without network or filesystem isolation.
- The scanned project's package configuration is not read for verification unless `--trust-repo-package-config` is given.
- Config files are size-limited, YAML anchors are rejected, and globs are matched in linear time.

### Experimental and known limitations

- The VS Code extension in `extension/` has never been run inside VS Code.
- `--resolve` has only been exercised on small projects.
- The opt-out for the strict verification policy (`strictVerification: false` / `--lenient-verification`) exists in code but is not yet available as a config key or flag.
- Catalog changes must be re-embedded (`catalog --embed`) before compiling, or the executable uses older rules than `dart run`.
- Provenance trailers currently record an empty-input hash as the catalog hash, and `verify-provenance` reports drift for a file that a later scan commit of the same run touched again.
- `helpers` finds nothing on the demo project's planted helpers.
- Duplicate detection finds whole-function copies far better than partial blocks.
- The top-level `--help` lists only the six core commands; the others are listed in the README.
