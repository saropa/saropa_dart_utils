# saropa_scan — status (single page)

Legend: VERIFIED = I ran analyze/tests myself. REPORTED = an agent says tests pass in a private copy. DOC = design only.

## 1. What works today
| Piece | Where | State |
|---|---|---|
| Scan engine + CLI (`scan`, `fix`, `dupes`, `catalog`, `init`, `exclude`) | tool/scanner/ | VERIFIED earlier (analyze clean, 138 tests); later changes REPORTED |
| ~476 matching rules (strings, datetime, collections, numbers/misc, seeds) | assets/catalog/seeds*.json | REPORTED; e2e golden for the demo is stale (5 tests fail until regenerated) |
| Fixer: edits, import insertion, dry-run, undo | lib/src/fix/ | REPORTED (40 tests) |
| Duplicate detector (`dupes`) | lib/src/clones/ | VERIFIED 17 tests; benchmark shows it is WEAK (see 3) |
| Low-priority handling for tests/example/tool | config.dart, scan.dart | VERIFIED |
| Progress events, cache, `--jobs`, gitignore, excludes | lib/src/{progress,cache,discovery}.dart | REPORTED (29 tests) |
| VS Code extension: refactored, 3 web screens, trust/security hardening | extension/ | REPORTED (105 tests); NEVER run inside VS Code |
| Demo project + e2e + robustness tests | demo/, test/e2e, test/robustness | REPORTED |
| Equivalence verifier for catalog rules | lib/src/verify/ | REPORTED |
| CI workflows, user docs, changelog, rollout plan | .github/, tool/scanner/docs | written, never run |

## 2. Built as modules but NOT wired into the CLI
Ten "wow" modules (adoption score, SARIF/CI gate, pre-commit hook, equivalence check, reverse suggestions, redundant helpers, intent search, impact/PR text, watch cache, heatmap); resolved-type check (`--resolve`); complexity metrics; verifier (`catalog --verify`); explain/why-not; provenance (comments, git commits, signing) if finished; dead code if finished. Each has a WIRING.md.

## 3. Known problems
- Duplicate detector recall is low (T1 46%, T3 16%) mainly from a doc-comment bug in block_normalizer.dart (fix queued).
- Giant chained clusters; boilerplate noise (fix in progress).
- Matcher cannot tell String from List/Set; no guards; some patterns unsupported (fix in progress).
- Compiled exe finds 0 catalog entries and exits 0 (silent false "clean"). Fix designed: embed catalog.
- Security: verifier executes project code; symlink/undo writes outside repo; extension trust (extension fixed; CLI fix in progress).
- CLI UX: no `doctor`, internal names in help, noisy default output.

## 4. Design docs only (nothing built)
plans/scanner/dupes/01-08 (granularity, variability, fuzzy tuning, 1-for-1 ladder, tests, scale, Flutter patterns, UX), research/01-14 (prior art, rule DSL, process/daemon, storage, extensibility, security, LLM role (cut from v1), semantic canonicalisation, perf, project model, users, Dart-native channels, corpus, explain), WOW_FEATURES_2.md, INTEGRATION_AND_OVERLAP.md (in progress).

## 5. Open decisions for the owner
1. Scope cut vs other Saropa extensions (overlap audit pending: metrics/dead-code vs saropa_lints).
2. Rule DSL v2 migration or keep JSON seeds.
3. Daemon/LSP now or later.
4. What to build first for duplicates (Phase 1 maximal-clone merging is the recommendation).
