# saropa_scan user guide

`saropa_scan` finds where your code could use `saropa_dart_utils` (primary purpose), can rewrite it (with undo), and finds repeated code worth extracting (also useful without the package). The README has the overview, the command table and the safety model; this guide covers day-to-day use. Exact options are always available with `saropa_scan <command> --help`.

## Install

From a checkout of this repository:

```
cd tool/scanner
dart pub get
dart run bin/saropa_scan.dart --help
```

Or compile a single executable: `dart compile exe bin/saropa_scan.dart -o saropa_scan`. The executable embeds the rule catalog, so it works from any folder. To use a different catalog set `SAROPA_SCAN_CATALOG=<dir>` or pass `--catalog-dir <dir>` (lookup order: flag, environment variable, `assets/catalog` next to the package, embedded copy). If you changed `assets/catalog`, re-embed before compiling (`catalog --embed`). Receiver-type checks look for an SDK via `DART_SDK`, `dart` or `flutter` on `PATH`, `FLUTTER_ROOT`, or a `dart-sdk/` next to the executable; with none they use a syntactic fallback and say so. Release binaries and global activation are planned (`plans/scanner/ROLLOUT.md`).

## Quick start

```
saropa_scan init                           # writes saropa_scan.yaml
saropa_scan scan path/to/project            # util opportunities (catalog rules + library match)
saropa_scan scan path/to/project --repeated # plus repeated code worth extracting
saropa_scan fix path/to/project --dry-run  # prints the diff
saropa_scan fix path/to/project            # applies the safe tier
```

The project root is the nearest ancestor of the target that contains `saropa_scan.yaml` or `pubspec.yaml`. Add `.saropa/scan/` to `.gitignore`.

Exit codes for every command: `0` clean, `1` findings at or above `--fail-on`, `2` error (bad option, path not found, empty catalog), `75` another scan holds the project lock or machine slot, `130` / `143` interrupted.

## scan [path]

| Option | Meaning |
| --- | --- |
| `-f, --format` | `text` (default), `json`, `jsonl`, `sarif`, `md`, `html` |
| `-o, --output` | Write the report to a file |
| `--min-confidence N` | Only report findings at or above N (0-1); replaces the default 0.5 display threshold |
| `--all` | Also show findings below 0.5, which are hidden by default (the summary says how many) |
| `--resolve` | Check the receiver type of every typed rule with the Dart analyzer (best after `dart pub get`; slower, fewer false positives) |
| `--no-resolve` | Skip the default check of type-ambiguous rules (those stay hidden or at low confidence, `safe` fixes become `review`) |
| `--no-lib-match` | Skip the library-match stage (config `libMatch: false`) |
| `--exclude-worktrees` | Skip nested git worktrees (directories whose `.git` is a file pointing into `.git/worktrees/`); config `excludeWorktrees: true`; default off. The scan root is never skipped |
| `--repeated` | Also report repeated-code clusters (config `scan.repeatedCode`); tune with the `dupes` options or `dupes:` config |
| `--lenient-verification` | Keep `safe` rules that verification could not prove (default strict: they become `review`) |
| `--max-file-bytes N` | Skip larger files (default 4 MiB) |
| `--files <path>` (repeatable), `--files-from <file>` | Scan only these files (`-` reads stdin); used by the pre-commit hook |
| `--changed-since <ref>` | Only files changed since a git ref |
| `--baseline <file>`, `--write-baseline <file>` | Ignore recorded findings / record the current ones |
| `--fail-on info\|warning\|none` | Severity that gives exit code 1 (default: config `failOn`) |
| `--config <file>` | Path to `saropa_scan.yaml` |
| `--low-priority skip\|low\|normal` | Treatment of tests, examples and tooling (default: config) |
| `--catalog-dir <dir>` | Use this catalog instead of the built-in rules |
| `--no-log` | Do not write the `.saropa/scan/` project log |

Shared by `scan`, `fix`, `dupes` and `libmatch`: `--progress jsonl|bar|none|auto`, `-j/--jobs auto|N`, `--no-cache`, `--no-gitignore`, `--exclude <glob>`, `--exclude-from <file>`, `--max-file-bytes`, `--lenient-verification` and the resource flags (see Resource governor below).

Output: text lines `file:line:col: severity: message (ruleId) [fix:tier]`, then a summary line (opportunities, files, hidden low-confidence, fixable, time, catalog hash) and footer lines: library-match counts, the project's `saropa_dart_utils` version status, safe rules downgraded as unverified, hidden type-ambiguous findings, governor notes ("throttled because ...", "results may be incomplete"). With `--repeated` the repeated-code clusters follow in their own section. `--format json` writes `{version, tool, toolVersion, root, summary, findings, saropaDartUtils, strictVerification, safeRulesDowngradedUnverified, hiddenTypeAmbiguous}`, where `summary` includes `utilsOpportunities`, `byUtil`, `needsUpgrade` and `repeatedCodeClusters`; `jsonl` one finding per line; `sarif` for code-scanning upload.

### Progress events

`--progress jsonl` prints events to stderr while stdout stays the report: `start`, `progress`, `done`, `error`. Resource events `lock` (`waiting`, `acquired`, `attached`, `busy`, ...) and `throttle` (`reason`, `jobs`, `sleepMs`) are also emitted; consumers should ignore unknown events. Each `progress` event carries `phase`, `done`, `total`, `file`, `elapsedMs`, `etaMs` and `cached`; they are throttled to 10 per second and `done`/`elapsedMs` never decrease. Phases: scan = `discover, scan`; dupes = `discover, extract, clones`; fix = `discover, scan, apply`. On SIGINT/SIGTERM the cache is flushed and `done` is sent with `"cancelled": true` before exit code 130/143. This is what the VS Code extension consumes.

### Speed: cache, jobs, gitignore, excludes

- Cache: `.saropa/scan/cache/scan-v1-<key>.json` stores per-file findings keyed by path and SHA-1 of the content, sealed with an HMAC keyed by a per-user secret kept outside the repository (a cache file from elsewhere is ignored). `<key>` hashes the tool version, the catalog and the findings-relevant config (`severities`, `ignore`, `minConfidence`), so changing any of them starts a fresh cache and removes the stale one. `lowPriority*` settings are applied after the cache and never invalidate it. A pre-filter skips parsing files that cannot match any active rule. `dupes` is not cached.
- `--jobs auto` (default) adapts the worker count to machine load; `--jobs N` uses N isolates as given. Output order is the same either way.
- `.gitignore` files (root, nested, `.git/info/exclude`) are honoured; ignored directories are never walked. `--no-gitignore` turns that off.
- `--exclude` / `--exclude-from` add globs for one run; `saropa_scan exclude add <glob>` persists one in `saropa_scan.yaml`, `exclude list [--all] [--json]` shows them, `exclude remove <glob>` removes one. Only the `exclude:` list is edited; comments and other lines are kept.

## fix [path]

| Option | Meaning |
| --- | --- |
| `--dry-run` | Print the diff, change nothing |
| `--safety safe\|review` | Highest tier to apply (default `safe`); `unsafe` is never applied |
| `--rule <id>` | Only these rules (repeatable) |
| `--limit N` | Apply at most N fixes |
| `--low-priority ...` | As for `scan` |
| `--undo [--run-id id]` | Undo the latest run, or a named one |
| `--comment off\|brief\|full`, `--comment-placement above\|eol` | Comment left at each fixed site (default `brief`, above the line) |
| `--[no-]provenance-manifest` | Write `.saropa/scan/provenance/<runId>.json` (default on) |
| `--[no-]git`, `--branch [name\|auto]`, `--commit-per rule\|cluster\|run`, `--allow-dirty`, `--sign auto\|always\|never`, `--sign-key`, `--[no-]notes`, `--co-author "Name <email>"` | Commit the fixes with provenance trailers (see below) |

1. `fix --dry-run` prints the unified diff. Imports are added automatically.
2. `fix` applies fixes up to `--safety`. The run prints a run id and journals every touched file.
3. `fix --undo` restores the latest run that has not been undone; `--run-id` selects one.
4. Review the diff and run your tests. Findings that are `review` tier need a human look: they can differ on edge cases such as empty strings or null.

Which tier a rule gets is decided by the verification policy: a `safe` rule stays `safe` only when its equivalence has been proven by `catalog --verify --allow-exec`; unverified `safe` rules are shown and applied as `review` ("safe not proven"). See README, Safety model.

### Git commits and provenance

```
saropa_scan fix . --branch auto --commit-per rule     # one commit per rule on saropa-scan/<timestamp>
saropa_scan verify-provenance --root .                # do the commits still match what was recorded?
saropa_scan revert --rule string.ensureSuffix         # git revert (also --run <id>, --step <n>, --dry-run)
saropa_scan comments strip lib --dry-run              # remove the "// saropa_scan:" comments again
```

Commits carry `Saropa-Scan-Rule/Run/Step/Assurance/Catalog/Manifest` trailers (and git notes under `refs/notes/saropa_scan`). `--git` is off unless asked for (`--git`, `--branch`, `--commit-per` or `provenance.git.enabled`); `--no-git` forces it off. Touched files must be unmodified unless `--allow-dirty` is given. `verify-provenance --strict` exits 1 on drift; drift means a recorded file was changed after the scan commit (including by a later scan commit touching the same file). Squashing or rebasing can remove the trailers, which `verify-provenance` then cannot see.

## libmatch [path]

Runs only the library-match stage (the same stage `scan` runs by default). It finds code that copies a `saropa_dart_utils` implementation and proposes the exact call, grading each finding: an exact copy whose inlining round trip reproduces the code is `safe`; copies that differ only in literals, or whose proof was inconclusive (`--include-unproven`), are `review`; near copies that differ from the util (`--diverges`, on by default) are leads for a latent bug, not replacements. `--preset strict|balanced|loose` sets the thresholds (default balanced), `--explain` lists candidates that were rejected and why, `--candidates kgram|ulf|both` picks the candidate provider (default both), `--index <file>` or `--lib <dir>` choose the util index (default: the prebuilt one, else the installed package), `--build-index [--out file]` writes a fresh index, `--derive-catalog <file>` writes candidate catalog rules from proven matches, `--flutter auto|yes|no` controls Flutter-only utils. On real apps the default preset is nearly silent (see README, Measured results); `loose` shows more and is mostly noise in the near tier.

## dupes [path]

Reports repeated code worth extracting into a shared helper, with a suggested name and parameters. It needs no package and is also what `scan --repeated` shows.

- Thresholds: a block must have at least `--min-statements` (6) statements. It is reported at 2 occurrences when substantial (at least `--large-block-statements` 8 statements or `--large-block-tokens` 60 tokens) and at 3 when small; override with `--min-occurrences-large`, `--min-occurrences-small`, or `--min-occurrences` for every size. The same defaults live in the `dupes:` config section.
- Matching: `--similarity` (0.85, token-LCS ratio), `--min-tokens`, `--max-gap`, `--ignore-literals` (on except in preset strict), `--ignore-identifiers`, `--ignore-types`, `--call-order-insensitive`. `--preset strict|balanced|loose|exploratory` bundles them; explicit flags win.
- Scope: `--cross-file-only`, `--include-tests`, `--low-priority skip|low|normal` (default: tests and examples are left out), `--no-boilerplate-filter`, `--show-nested` (also list clusters explained by a bigger one).
- Noise filters (always on, counted in the run stats): generated files, test/example/fixture/translation paths, data tables and declaration-only shapes, tiny expression clusters, boilerplate-sized mega clusters, single-file idioms.
- Analysis: `--sweep FROM:TO:STEP` prints cluster counts per similarity threshold instead of findings; `--explain-pair a.dart:10,b.dart:20` explains why two places are or are not similar; `explain-cluster clone-001` explains a cluster (ids are stable only for identical options; findings also carry a `stableId`).
- Output: `-f/--format`, `--min-confidence`, `--fail-on`, `--no-complexity-weight` (rank by size only), `--no-log`. `--engine` accepts only `classic`.

The matcher is structural. Expect whole-function copies to be found far more reliably than partial blocks, and expect about half of what is reported on real code to be something you will not extract (measured around 52 percent precision on a hand-labelled sample after the noise filters).

## catalog

`--list` lists matchable rules and the verification summary; `--refresh` regenerates `generated.json` (and the embedded copy) from the library (`--lib <dir>` if not auto-found); `--embed` regenerates `lib/src/catalog/builtin_catalog.g.dart` from the catalog directory; `--verify --allow-exec` runs every `safe` rule against its replacement and writes `verification.json` (`--repo-root`, `--batch-size`, `--dart`, `--trust-repo-package-config`). `--verify` executes generated code: see the security note in the README.

## init, exclude, doctor, explain

- `init [dir] [--force]` writes a starter `saropa_scan.yaml`.
- `doctor [--json] [--why-skipped <relative path>]` checks SDK constraint, `package_config.json`, catalog source and size, config keys (and where each value came from), excludes, low-priority folders, cache, last run, versions (`versions.*`: project, catalog and library-index util versions and whether they are compatible), the library index, git and `.gitignore`, and resource governance.
- `explain <file>:<line>` shows the normalised code at a line and the closest rules; `explain <ruleId>` shows a rule's patterns, tier and notes; `why-not <ruleId> <file>:<line>` reports how far the pattern got and the first token that differed. All accept `--json`.

## Reports and project health

- `stats [--json] [--badge file.svg|file.json] [--top N] [--min-adoption PCT] [--history]` reports an adoption score (adopted vs still-replaceable), the lowest packages and files, an effort estimate, and records a trend in `.saropa/scan/history`.
- `heatmap [-o file.html] [--json]` writes an HTML treemap (default `.saropa/scan/heatmap.html`).
- `helpers [--json] [-o findings.json]` finds project-local helpers that re-implement a util (delete the helper, redirect callers).
- `tests [--findings f.json] [--duplicates] [--json]` classifies the project's tests against proposed replacements (report only). `upstream [util-id|hash] --out dir --consent` writes a scrubbed test pack for `saropa_dart_utils`; nothing is posted. `ulf <index|stats|lookup|dupes|...>` is a prototype of the unified hash index.
- `search <words> [-n N] [--capabilities CAPABILITIES.md]` finds utils by intent.
- `pr-description [--changelog] [-o file]` drafts a PR description from the last run.
- `share export [--preview]` / `share rank` write and combine anonymous hash-only summaries; nothing is uploaded.
- `watch [--interval ms] [--max-cycles N] [--json]` rescans on change.
- `verify-equivalence --allow-exec --rule <id>` or `--original <expr> --replacement <expr> [--type T --param x --sample lit ...]` checks one rule or snippet pair on sample inputs; it runs generated code (scrubbed environment, timeout, no network/filesystem isolation).

## Configuration: saropa_scan.yaml

Paths are relative to the file. Globs: `*` (no `/`), `**` (any), `?`. The full key table (including the `provenance:` section) is in the README. Summary of defaults: `include` all `.dart`; built-in excludes (`.dart_tool`, `build`, `.saropa/scan`, generated `*.g.dart`, `*.freezed.dart`, `*.mocks.dart`); `minConfidence: 0.0`; `failOn: info`; `lowPriority` for tests, `integration_test`, `example`, `benchmark`, `tool`; `lowPriorityMode: low`; `lowPriorityFactor: 0.5`; `catalog: []`.

## Suppression

- `// saropa_scan:ignore <ruleId>[, <ruleId>]` on the finding's line or the line before. With no ids it suppresses all rules.
- `// ignore: <ruleId>[, <ruleId>] -- reason` and `// ignore_for_file: <ruleId>` (standard analyzer syntax) work for scanner rule ids; a bare `// ignore:` suppresses nothing.
- `// saropa_scan:ignore-file <ruleId>` anywhere in a file suppresses that rule for the whole file.

## Low-priority mode

Code matching `lowPriority` globs: `skip` = not scanned; `low` = info severity, confidence multiplied by `lowPriorityFactor` (so with the default 0.5 most findings fall under the display threshold and are hidden unless `--all`), fixes downgraded to `review`; `normal` = like other code. Override per run with `--low-priority`. `dupes` leaves low-priority code out of clusters unless `--low-priority normal`.

## Baselines and CI

```
saropa_scan scan --write-baseline saropa_baseline.json                       # adopt: record today's findings
saropa_scan scan --baseline saropa_baseline.json --fail-on warning           # CI: only new findings fail
saropa_scan ci init                                                          # write .github/workflows/saropa_scan.yml
saropa_scan ci check --baseline .saropa/scan/baseline.json --annotations     # fail only on NEW findings
saropa_scan ci check --write-baseline .saropa/scan/baseline.json            # accept everything, exit 0
saropa_scan hooks install                                                    # pre-commit: scan staged files only
```

SARIF upload: `saropa_scan scan --format sarif -o saropa.sarif`, then `github/codeql-action/upload-sarif`. Use `--changed-since origin/main` or `--files-from` on pull requests to scan only touched files. `ci init --exe dart-run|compiled`, `--tool-dir`, `--dart-version`, `--dry-run` and `--force` control the generated workflow. `hooks install --command "<how to run saropa_scan>"` sets what the hook runs; `--force` replaces a foreign hook (the old one is kept as `pre-commit.bak`).

## Resource governor

`scan`, `dupes`, `fix` and `libmatch` share these flags. Defaults are chosen so a scan can run next to the Dart analysis server and saropa_lints.

| Flag | Meaning |
| --- | --- |
| `--lock wait\|fail\|attach\|off` | Another scan in the same project: wait (default, `--lock-timeout` 60 s, then exit 75), fail at once (exit 75), attach (reuse its finished result when it ran the same arguments; 120 s), or ignore the lock |
| `--max-concurrent-scans N` | Scans at once on this machine across projects (default 1) |
| `--priority normal\|low\|idle` | Process priority (default low); `--no-priority-change` leaves it alone |
| `-j, --jobs auto\|N` | Worker isolates; `auto` adapts to load |
| `--max-cpu P` | Approximate CPU cap in percent of the machine (duty cycling) |
| `--max-memory MB` | Memory budget; reduces workers, may stop early with a "results may be incomplete" note |
| `--min-free-memory MB` | One worker when free memory is lower (default 512) |
| `--defer-if-busy N` | Wait up to N seconds for a busy analysis server / saropa_lints, then run at a reduced rate |

Scan-on-save integrations should pass `--lock fail` and treat exit 75 as "already running". `doctor` shows the lock holder, machine slots, detected analyzers and the chosen plan.

## Project log

Every run writes `.saropa/scan/` (all access goes through a gateway that refuses symlinks and path escapes): `last_run.json`, `run.log`, `history/<timestamp>.json`, `cache/`, and for fixes `undo/` and `provenance/` (plus `libmatch/` caches, `scan.lock` while a scan runs, and `heatmap.html`, `share.json`, `baseline.json` when those commands run). Use `--no-log` on `scan`/`dupes` to leave the directory untouched.

## Troubleshooting

See the FAQ in the README. Quick list: nothing found -> `--all`, `doctor --why-skipped`, `why-not`; exit 2 with "no matchable rules" -> catalog not found, set `SAROPA_SCAN_CATALOG`; exit 75 -> another scan holds the lock (`--lock wait` or `attach`); wrong finding on your own class -> `--resolve` or `// saropa_scan:ignore`.
