# saropa_scan

`saropa_scan` reads a Dart or Flutter project and does two things. It finds where your code could use `saropa_dart_utils` (for example `s[0].toUpperCase() + s.substring(1)` instead of `s.capitalize()`), using hand-written catalog rules plus a library match that spots copies of util implementations; both run by default. And it finds repeated code worth extracting into shared helpers, which is useful with or without the package (`dupes`, or `scan --repeated`). It can rewrite code for you, with every change journalled and undoable. It is a separate package in this repository (`tool/scanner`), so the published library gains no dependencies. It only parses source; it never builds or runs your code (the one exception is the opt-in `--allow-exec` verification, see [Safety model](#safety-model)).

Status: version 0.1.0, pre-release. See [`plans/scanner/STATUS.md`](../../plans/scanner/STATUS.md) for what is verified and what is not.

## Install and build

Requires the Dart SDK (3.5 or newer). From a checkout of this repository:

```
cd tool/scanner
dart pub get
dart run bin/saropa_scan.dart --help          # run from source (JIT)
dart compile exe bin/saropa_scan.dart -o saropa_scan   # single native executable (AOT)
```

The compiled executable carries its own copy of the rule catalog (embedded at build time), so you can copy it anywhere. Details and caveats are in [FAQ](#faq-and-troubleshooting). `--resolve` needs `dart` on `PATH` (or `DART_SDK` set) to locate the SDK.

## Five-minute quick start

```
saropa_scan init                           # write a starter saropa_scan.yaml
saropa_scan scan path/to/project           # list findings (exit 1 when there are any)
saropa_scan fix path/to/project --dry-run  # show the diff, change nothing
saropa_scan fix path/to/project            # apply the "safe" fixes
saropa_scan fix path/to/project --undo     # put everything back
saropa_scan dupes path/to/project          # report repeated code worth extracting (also: scan --repeated)
```

Add `.saropa_scan/` to your `.gitignore`: every run writes its log, cache and undo journal there. Try it on the bundled sample first: [`demo/`](demo/README.md) (always work on a copy when you use `fix`).

A finding looks like this:

```
lib/formatting/text_format.dart:7:10: info: Consider string.capitalize() (safe on empty strings; the manual form throws on ""). Replace with `s.capitalize()`. (string.capitalize) [fix:review]
...
39 findings in 12 files (15 scanned), 5 hidden low-confidence (--all to show), 39 fixable, 0.1s, catalog 525 rules #65bd70f2.
```

`[fix:safe]` and `[fix:review]` are the safety tier of the proposed rewrite (see [Safety model](#safety-model)).

## Commands

`saropa_scan <command> --help` prints the exact options of each command. (The top-level `--help` currently lists only the first six commands; all of the following exist.)

| Command | What it does |
| --- | --- |
| `scan [path]` | Find code replaceable by `saropa_dart_utils`. Formats: text, json, jsonl, sarif, md, html. |
| `fix [path]` | Apply rewrites (`--dry-run`, `--safety safe\|review`, `--rule`, `--limit`, `--undo`, provenance and git options). |
| `dupes [path]` | Find repeated code worth extracting into shared helpers (clone detection; needs no package). Reports a block that appears 2 times when it is substantial (>= 8 statements or >= 60 tokens) and 3 times when small; tune with `--min-occurrences-large/-small`, `--large-block-statements/-tokens` or the `dupes:` config section. Also `--preset`, `--similarity`, `--min-tokens`, `--max-gap`, `--ignore-literals`, `--sweep`, `--explain-pair`, `--show-nested`, `--engine classic`. |
| `catalog` | `--list` rules, `--refresh` the generated reference entries, `--embed` the built-in copy, `--verify --allow-exec` rule equivalence. |
| `init [dir]` | Write a starter `saropa_scan.yaml` (`--force` to overwrite). |
| `exclude list\|add\|remove` | Edit the `exclude:` list of `saropa_scan.yaml` (comments and other lines are kept). |
| `explain <file>:<line>` / `explain <ruleId>` | Why a location is flagged, or what a rule does. |
| `why-not <ruleId> <file>:<line>` | Why a rule did not match somewhere (shows the first token that differs). |
| `explain-cluster <id>` | Why code blocks were grouped as one duplicate cluster (`clone-001`, ...). |
| `doctor` | Check SDK, catalog, config, excludes, cache, git; `--why-skipped <path>` explains why discovery skips a file. |
| `comments strip [path]` | Remove the `// saropa_scan:` comments that `fix` left at fixed sites (`--dry-run`). |
| `verify-provenance` | Check that scan commits still match what the tool recorded (`--strict` exits 1 on drift). |
| `revert` | `git revert` fix commits by `--run`, `--rule` or `--step` (history is kept). |
| `stats` | Adoption score per file and package, trend, impact estimate (`--badge`, `--min-adoption`). |
| `heatmap` | HTML treemap of the project (area = lines, red = replaceable code). |
| `ci init\|check` | `init` writes a GitHub Actions workflow; `check` fails only on findings that are new relative to a baseline. |
| `hooks install\|uninstall` | Git pre-commit hook that scans only staged Dart files. |
| `verify-equivalence --allow-exec` | Run a rule or an `--original`/`--replacement` snippet pair against sample inputs. |
| `helpers` | Find project-local helper functions that re-implement a util. |
| `search <words>` | Find a util by intent (reads `CAPABILITIES.md`). |
| `share export\|rank` | Write an anonymous, hash-only summary of repeated code (nothing is uploaded); rank utils across summaries. |
| `pr-description` | Draft a PR description and changelog entry from the last scan/fix run. |
| `watch` | Poll for file changes and print a one-line summary per change. |

`scan` runs the library match by default (`--no-lib-match` or `libMatch: false` turns it off) and reports opportunities to use `saropa_dart_utils` first; `--repeated` (config `scan.repeatedCode`) adds a second, peer section of repeated code. Findings that need a newer `saropa_dart_utils` than the project locks carry `needsUpgrade: '>=x'` (the fix is still offered as `fix.requiresUpgrade`); `doctor --json` shows `projectUtilVersion`, `catalogUtilVersion`, `libindexUtilVersion` and `compatible`. `safe` catalog rules must be proven by verification (strict by default; `--lenient-verification` or `strictVerification: false` opts out).

Flags shared by `scan`, `fix` and `dupes` (most other commands accept them too):

| Flag | Meaning |
| --- | --- |
| `--progress jsonl\|bar\|none\|auto` | `jsonl` writes one JSON event per line to stderr (stdout stays the report): `start`, `progress` (`phase`, `done`, `total`, `file`, `elapsedMs`, `etaMs`, `cached`; at most 10 per second), `done` (`summary`), `error`. `auto` (default) draws a single-line bar on a terminal and prints nothing otherwise. |
| `-j, --jobs N` | Worker isolates (default: cores - 1; `1` runs in-process). Output is identical for every N. |
| `--no-cache` | Neither read nor write `.saropa_scan/cache/`. |
| `--no-gitignore` | Do not honour `.gitignore` files (root, nested and `.git/info/exclude`). |
| `--exclude <glob>`, `--exclude-from <file>` | Extra exclude globs for this run. |

Exit codes: `0` clean, `1` findings at or above `--fail-on`, `2` error (bad option, missing path, empty catalog), `130` / `143` interrupted by SIGINT / SIGTERM (cache flushed, a final `done` event with `"cancelled": true` is emitted).

### What `scan` hides by default

Findings below confidence 0.5 are hidden and counted in the summary ("5 hidden low-confidence"). Use `--all` to show them, or `--min-confidence N` to choose your own threshold (which also turns the default hiding off). The `minConfidence` config key sets a floor that is applied before display.

## Configuration

`saropa_scan.yaml` (written by `init`). The project root is the nearest ancestor of the target that contains `saropa_scan.yaml` or `pubspec.yaml`. Paths are relative to the file; globs use `*` (no `/`), `**` (anything) and `?`. A file larger than 1 MB, or one that uses YAML anchors/aliases, is ignored with a message.

| Key | Default | Meaning |
| --- | --- | --- |
| `include` | every `.dart` under the target | Roots or globs to scan. |
| `exclude` | built-ins + yours | Built-ins: `.dart_tool`, `build`, `.saropa_scan`, `*.g.dart`, `*.freezed.dart`, `*.mocks.dart`. Your entries are added. |
| `severities` | none | Map `ruleId: info\|warning\|off`. |
| `ignore` | `[]` | Rule ids to disable. |
| `minConfidence` | `0.0` | Drop findings below this confidence. |
| `failOn` | `info` | `info`, `warning` or `none`: lowest severity that gives exit code 1. |
| `lowPriority` | tests, `integration_test`, `example`, `benchmark`, `tool` | Globs for low-priority code. |
| `lowPriorityMode` | `low` | `skip` (not scanned), `low` (info severity, confidence times the factor, so most of it falls under the 0.5 display threshold; fixes need review) or `normal`. |
| `lowPriorityFactor` | `0.5` | Confidence multiplier in `low` mode. |
| `catalog` | `[]` | Extra catalog directories (same JSON format as `assets/catalog`; they override rules with the same id and pattern). |
| `provenance` | see below | Comment, manifest and git options for `fix`. |

`provenance:` keys (command-line flags win):

| Key | Default | Meaning |
| --- | --- | --- |
| `comment` | `brief` | `off`, `brief` (one comment above each fixed site) or `full`. |
| `placement` | `above` | `above` or `eol` (end of line, used only where that is provably safe). |
| `manifest` | `true` | Write `.saropa_scan/provenance/<runId>.json`. |
| `git.enabled` | `false` | Commit applied fixes (also switched on by `--git`, `--branch`, `--commit-per`). |
| `git.branch` | off | `true` or a branch name; created before the fix. |
| `git.commitPer` | `run` | `rule`, `cluster` or `run`. |
| `git.allowDirty` | `false` | Allow unrelated local changes. |
| `git.sign`, `git.signKey` | `auto` | `auto` (follow git config), `always`, `never`. |
| `git.notes` | `true` | Write git notes under `refs/notes/saropa_scan`. |
| `git.commitManifest` | `true` | Force-add the manifest to the commit. |
| `git.coAuthors` | `[]` | `Name <email>` trailers. |

Suppress a finding with `// saropa_scan:ignore <ruleId>[, <ruleId>]` on the same or the previous line (no id suppresses every rule), or a whole file with `// saropa_scan:ignore-file <ruleId>`.

Environment: `SAROPA_SCAN_CATALOG=<dir>` points at a catalog directory. Catalog lookup order is `--catalog-dir`, then `SAROPA_SCAN_CATALOG`, then `assets/catalog` next to the package, then the embedded copy. An explicitly named directory is never silently replaced.

## How matching works

Rules are templates written in Dart, for example `$1[0].toUpperCase() + $1.substring(1)`. The scanner parses each file, turns it into a canonical token stream, and looks for that template in it.

- Spacing, line breaks, comments and the names of local variables and parameters do not matter: `name[0].toUpperCase() + name.substring(1)` and `s [0]  .toUpperCase()+s.substring( 1 )` are the same code.
- A hole such as `$1` matches any operand expression; if the same hole appears twice it must match the same expression each time.
- Rules may carry guards (for example "the receiver is a plain identifier", "no null-aware access"); see [docs/RULE_AUTHORING.md](docs/RULE_AUTHORING.md).

Honest limits:

- Matching is syntactic. The scanner has no type information, so it cannot always tell a `String` from a `List`, or your own class from a core one. A class that happens to define `isNotEmpty` and `last` can be flagged as `list.lastOrNull`.
- `scan --resolve` narrows this: it asks the Dart analyzer for the receiver's static type, drops provable mismatches, raises confidence slightly (+0.05) for proven matches and downgrades `safe` fixes it cannot resolve to `review`. It needs `dart pub get` in the target, is slower, and has been exercised only on small projects.
- A finding means "this code looks like a re-implementation", not "this code is wrong". Review before applying anything; behaviour can differ on edge cases (empty strings, null, exceptions), which is exactly what the safety tiers describe.
- Clone detection (`dupes`) is structural and approximate; it finds whole-function copies far better than partial blocks (see STATUS for measured recall).

## Safety model

Every rule has a tier:

| Tier | Meaning | Applied by |
| --- | --- | --- |
| `safe` | Behaves the same as the original for all inputs of the receiver type, and this has been checked. | `fix` (default) |
| `review` | Same in normal use, differs on edge cases (empty, null, exceptions) or has not been proven. | `fix --safety review` |
| `unsafe` | Report only. | never |

Verification policy: the catalog ships with `verification.json`, produced by `catalog --verify --allow-exec`, which runs each rule's original and replacement on synthesised edge-case inputs against the real library. A rule declared `safe` is applied as `safe` only when the report proves it equivalent (`verified`); rules that diverged, errored, could not be verified (for example because the util needs Flutter) or are missing from the report are shown and applied as `review`, with the reason in their notes ("safe not proven: ..."). This strict behaviour is the default of the catalog loader. An opt-out for unverifiable rules (`strictVerification: false` in the config, `--lenient-verification` on the command line) is described in the code but is not yet exposed as a config key or flag; see STATUS. Verification never upgrades a rule. In low-priority code, fixes are downgraded to `review` as well.

Other protections:

- `fix --dry-run` prints the unified diff and changes nothing. Each applied run is journalled under `.saropa_scan/undo/` and `fix --undo [--run-id id]` restores the files. Fixes refuse symlinked or out-of-tree targets; a journal that tries to write outside the project is rejected.
- Provenance: by default each fixed site gets a one-line comment (`// saropa_scan: <rule> (was: <old code>) [<hash>]`, remove them later with `comments strip`) and a manifest records file hashes before and after. With `--git` / `--commit-per` / `--branch` the fixes become commits with `Saropa-Scan-*` trailers (and optional notes, signing, co-author). `verify-provenance` checks the recorded hashes against the current tree; `revert` uses `git revert`. What this proves: that a commit was produced by this tool and what the files looked like right after. What it does not prove: that the change is correct, that the tool's catalog was trustworthy, or that nobody edited the trailers (a rebase or squash can drop them). `verify-provenance` also reports "drift" when a later commit, including a later scan commit touching the same file, changed a recorded file.
- Nothing is executed by default. `catalog --verify` and `verify-equivalence` generate small Dart programs and run them; they refuse to run without `--allow-exec`. The child process gets a scrubbed environment (no inherited secrets, temporary HOME and working directory), output size limits and a hard timeout; extra imports given to `verify-equivalence --import` are limited to `dart:` core libraries and `package:saropa_dart_utils/...`. This is not an OS sandbox: network and filesystem are not isolated, so only run it on code you trust. The scanned project's `package_config.json` is never read unless you pass `--trust-repo-package-config`.
- `share export` writes only hashes and rounded counts (no source, paths or repository name) to a local file; nothing is uploaded. `--preview` shows exactly what would be written.
- Config and globs are bounded: oversized files, YAML anchors and pathological globs are rejected or matched in linear time.

## The catalog

The catalog is a set of JSON files under `assets/catalog/`. At the time of writing it holds 1506 entries: 993 generated reference entries (documentation of public util members, never matched) and 526 hand-written rules in five `seeds*.json` files, of which 525 are matchable (509 `tokens`, 16 `regex`) across 252 distinct rule ids. By area (rule entries): string 129, datetime 137, num 62, iterable 54, list 42, map 20, object 13, int 12, bool 8, hex 8, enum 7, url 6, and 18 more across color, double, duration, json, random, uuid, validation and others. `catalog --list` prints the matchable ones.

Embedded versus disk: the compiled executable and any run without a catalog on disk use the copy embedded in `lib/src/catalog/builtin_catalog.g.dart` (regenerate with `catalog --embed`, `catalog --refresh`, or `dart run tool/gen_embed.dart`). A source checkout reads `assets/catalog/` directly. `scan` prints the catalog hash in its summary line so you can tell which copy was used. If you edit rules or the verification report, re-embed before compiling (a test compares the two copies). Of the 250 rules declared `safe`, 74 are proven by the current `verification.json`; the other 176 are applied as `review` (`catalog --list` prints this summary).

## FAQ and troubleshooting

**The compiled exe says "no matchable rules found" or exits 2.** It could not find a catalog. A current build embeds one; if you built an old executable, or a custom catalog directory is empty, set `SAROPA_SCAN_CATALOG=<dir>` or pass `--catalog-dir`. The scanner refuses to run with zero rules rather than report a false "clean".

**A finding I expected is not shown.** Try, in order: `scan --all` (it may be under the 0.5 confidence threshold, which is the normal case for tests and examples in `low` mode); check `lowPriorityMode` and `exclude`; `doctor --why-skipped <path>` (is the file excluded, gitignored or generated?); `why-not <ruleId> <file>:<line>` (shows the first token where the pattern diverges); `explain <file>:<line>` (closest rules).

**A finding is wrong (a custom class gets flagged).** Run `scan --resolve` (needs `dart pub get`), suppress with `// saropa_scan:ignore <ruleId>`, or add the rule to `ignore:`. Please report it; a wrong `safe` fix is treated as a bug.

**Exit code 1 in CI but I only want new findings.** Use `ci check` with a baseline, or `scan --baseline f --fail-on warning`. Most catalog findings are `info`, so `--fail-on warning` makes `scan` exit 0 unless you raised severities.

**Stale results after changing config or catalog.** The cache is keyed by file hash, tool version, catalog and findings-relevant config, so it invalidates itself; `--no-cache` bypasses it.

**`fix` refuses to commit.** With `--git` the working tree must be clean for the files being fixed (`--allow-dirty` permits unrelated changes) and git must be available.

**`search` says CAPABILITIES.md not found.** Run it inside this repository or pass `--capabilities <file>`.

## More documentation

- [docs/USER_GUIDE.md](docs/USER_GUIDE.md): day-to-day usage, baselines, CI, fix and undo.
- [docs/RULE_AUTHORING.md](docs/RULE_AUTHORING.md): writing and verifying catalog rules.
- [docs/ARCHITECTURE_OVERVIEW.md](docs/ARCHITECTURE_OVERVIEW.md): how the pieces fit.
- [demo/README.md](demo/README.md): the sample project with expected output.
- [bench/README.md](bench/README.md) (clone-detector injection benchmark) and [corpus/README.md](corpus/README.md) (run over pinned pub.dev packages).
- [CHANGELOG.md](CHANGELOG.md).
- Design and plans: [`plans/scanner/`](../../plans/scanner/) (`ARCHITECTURE.md` is the contract, `STATUS.md` the current state, `ROLLOUT.md` the release plan).
- CI: `.github/workflows/scanner.yml` (analyze, test, build executables for Linux, macOS and Windows) and `extension.yml` for the VS Code extension in `extension/`, which shells out to this CLI.
