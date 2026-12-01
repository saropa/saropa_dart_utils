# saropa_scan: status (one page)

Last checked: 2026-12-01 against the current tree (version 0.1.0, pre-release). "Verified" means I ran it myself on that date; "tests pass" means the named test files passed in this tree.

## 1. What works (verified)

| Piece | State |
| --- | --- |
| `scan` on the demo project: text/json/jsonl/sarif, default hiding below 0.5 confidence (`--all`), `--fail-on`, `--low-priority skip\|low\|normal`, `--progress jsonl`, exit codes 0/1/2 | verified (37 findings shown, 4 hidden, exit 1; `--fail-on warning` exit 0; missing path exit 2) |
| `fix --dry-run`, `fix` (safe tier), `fix --safety review`, `fix --undo` on a copy of the demo | verified (14 safe fixes in 9 files; review applies all 41; re-scan clean; undo restores) |
| Provenance: fix-site comments, manifest, `--branch auto --commit-per rule`, notes, `verify-provenance`, `revert --dry-run`, `comments strip --dry-run` | verified on a git copy (7 commits); see known problems |
| `dupes` on the demo: 6 findings (the planted 3-file cluster plus a small expression cluster) | verified |
| `--resolve` on a tiny project with `dart pub get`: drops a custom class that looks like a list | verified; needs `dart` on PATH when compiled |
| Other commands run and print sensible output on the demo: `doctor`, `explain`, `why-not`, `stats`, `heatmap`, `helpers`, `ci check`, `watch`, `share export --preview`, `pr-description`; all 24 commands answer `--help` | verified |
| Compiled executable (AOT): embedded catalog; `catalog --list` shows 1506 entries, 525 matchable rules (252 ids), hash `#8d4bcbc4`, identical to the disk catalog | verified |
| Strict verification policy: unproven `safe` rules are applied as `review` (74 of 250 declared-safe rules proven, 176 downgraded) | verified by `catalog --list`; the default is strict in the loader |
| Tests: `test/e2e` and `test/cli_core` (including the embedded-catalog check and demo goldens) | pass in this tree. The full suite was not completed in a stable snapshot: other work was changing files while it ran, so I make no claim about it. |
| Catalog, cache, `--jobs`, gitignore, excludes, low-priority handling, guards, security hardening (opt-in `--allow-exec`, scrubbed child environment, path checks for fix/undo) | implemented, covered by tests in their own folders |
| CI workflow `.github/workflows/scanner.yml` (analyze, test, executables for three OSes) | written; never seen running |

## 2. Experimental or unproven

- The VS Code extension (`extension/`) has never been run inside VS Code.
- `--resolve` has only been tried on small projects.
- The equivalence verifier executes generated Dart with no network or filesystem isolation; it is opt-in only.
- Reports of drift from `verify-provenance`: see below.

## 3. Known problems

- The strict-verification opt-out (`strictVerification: false`, `--lenient-verification`) exists in `lib/src/verify/apply_verification.dart` but is not wired to the config file or the CLI. Pending.
- Top-level `saropa_scan --help` lists only 6 of the 24 commands.
- Without `--resolve` the matcher is purely syntactic: the demo's custom `Stack` class is flagged as `list.lastOrNull` with a `safe` fix.
- Provenance trailers store the SHA-256 of empty input as the catalog hash (`e3b0c442...`); `verify-provenance` reports DRIFTED for files touched by a later scan commit of the same run; `revert --dry-run --rule` etc. work, but the drift message is misleading.
- `helpers` reports nothing for the demo's two planted redundant helpers.
- `doctor` reports scanner version 0.2.0 (cache constant) while `--version` says 0.1.0, and looks for `assets/catalog` relative to the working directory.
- Duplicate detector recall (injection benchmark, this repo's `lib`, seed 1, 12 per operator, run 2026-12-01; about 23 samples per type, differences under 20 points are noise): clone type 1 found 46% (67% counting partial), type 2 found 61% (65%); whole functions 77%, partial blocks 32%; 0 decoy false positives. Type 3 operators were not generated for this source root, so type 3 is unmeasured today (last published number: 16%).
- `fix` also applies the hidden low-confidence findings when run with `--safety review`.

## 4. Design only (nothing or little built)

`plans/scanner/dupes/01-09`, `plans/scanner/research/01-14`, `WOW_FEATURES_2.md`, `INTEGRATION_AND_OVERLAP.md`, `METRICS_LINTS_INTEGRATION.md`, `DEADCODE_DESIGN.md` (dead-code detection is not a command), a daemon/LSP, a rule DSL v2, release binaries and pub.dev publishing (`ROLLOUT.md`).

## 5. Next steps

1. Wire `strictVerification` / `--lenient-verification` (or remove the mention).
2. List all commands in the top-level help.
3. Fix the catalog hash in provenance trailers and the drift report for same-run commits.
4. Improve block-level duplicate recall; add type 3 operators to the benchmark.
5. Run the full test suite on a quiet tree and record the count here; dogfood on other Saropa repos (`ROLLOUT.md` phase 1).
6. Run the extension in VS Code.

## 6. Open decisions for the owner

Scope against other Saropa extensions (metrics and dead code vs saropa_lints); rule DSL v2 or keep JSON seeds; daemon/LSP now or later; what to build first for duplicates.
