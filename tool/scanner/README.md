# saropa_scan

`saropa_scan` reads a Dart or Flutter project and does two things. It finds where your code could use `saropa_dart_utils` (for example `s[0].toUpperCase() + s.substring(1)` instead of `s.capitalize()`), using hand-written catalog rules plus a library match that spots copies of util implementations; both run by default. And it finds repeated code worth extracting into shared helpers, which is useful with or without the package (`dupes`, or `scan --repeated`). It can rewrite code for you, with every change journalled and undoable. It is a separate package in this repository (`tool/scanner`), so the published library gains no dependencies. It only parses source; it never builds or runs your code (the one exception is the opt-in `--allow-exec` verification, see [Safety model](#safety-model)).

Status: version 0.1.0, pre-release. See [`plans/scanner/STATUS.md`](../../plans/scanner/STATUS.md) for what is verified and what is not, and [Known limitations](#known-limitations) below before relying on it. A VS Code extension, "Saropa Utils" (`saropa.saropa-utils`, in `extension/`), shells out to this CLI.

## Install and build

Requires the Dart SDK (3.5 or newer). From a checkout of this repository:

```
cd tool/scanner
dart pub get
dart run bin/saropa_scan.dart --help          # run from source (JIT)
dart compile exe bin/saropa_scan.dart -o saropa_scan   # single native executable (AOT)
```

The compiled executable carries its own copy of the rule catalog (embedded at build time), so you can copy it anywhere. Details and caveats are in [FAQ](#faq-and-troubleshooting). Receiver-type resolution (on by default for type-ambiguous rules) looks for a Dart SDK in this order: `DART_SDK`, `dart` on `PATH` (including Flutter's shim), `FLUTTER_ROOT`, `flutter` on `PATH`, an SDK next to the executable. With none found it prints one warning and falls back to a syntactic type proof (literals, declared types, casts); nothing is bundled.

## Five-minute quick start

```
saropa_scan init                           # write a starter saropa_scan.yaml
saropa_scan scan path/to/project           # util opportunities: catalog rules + library match (exit 1 when there are any)
saropa_scan scan path/to/project --repeated  # ... plus repeated code worth extracting
saropa_scan fix path/to/project --dry-run  # show the diff, change nothing
saropa_scan fix path/to/project            # apply the "safe" fixes
saropa_scan fix path/to/project --undo     # put everything back
saropa_scan dupes path/to/project          # only the repeated-code report (needs no package)
saropa_scan libmatch path/to/project       # only the library-match stage
```

Add `.saropa/scan/` to your `.gitignore`: every run writes its log, cache and undo journal there (see [State directory](#state-directory)). Try it on the bundled sample first: [`demo/`](demo/README.md) (always work on a copy when you use `fix`).

A finding looks like this (output on the bundled demo). Every finding states its reason after `Why:`, taken from the rule's catalog `why` (library-copy findings get a reason from their match tier):

```
lib/formatting/text_format.dart:7:10: info: Consider string.capitalize() (safe on empty strings; the manual form throws on ""). Why: capitalize() returns an empty string unchanged, where indexing [0] throws a RangeError. Other input gives the same text, emoji and accents included, except a cased letter outside the Basic Multilingual Plane (such as Deseret), which only the util upper-cases. Replace with `s.capitalize()`. (string.capitalize) [fix:review]
...
lib/utils/copied_utils.dart:11:3: info: This code reimplements saropa_dart_utils `GeneralIterableExtensions.distinctBy`; replace it with `return items.distinctBy(keyOf);` (replaces the statements). Verified: inlining the util at this call site reproduces the code exactly. Why: A private copy drifts: fixes and edge-case handling added to the shared, tested util never reach it. (lib.iterable.distinctBy) [fix:safe]
39 opportunities to use saropa_dart_utils in 13 files (16 scanned), 4 hidden low-confidence (--all to show), 39 fixable, 0.5s, catalog 543 rules #24e26015.
library match: 1 finding(s), 7 agreed with catalog rules, 1102 util members (util index built into the executable).
saropa_dart_utils: not a dependency of this project (suggestions assume you adopt it).
4 safe rules downgraded (unverified); use --lenient-verification to keep them safe.
```

`[fix:safe]` and `[fix:review]` are the safety tier of the proposed rewrite (see [Safety model](#safety-model)).

## Commands

`saropa_scan --help` lists every command in groups; `saropa_scan <command> --help` prints the exact options of each.

| Command | What it does |
| --- | --- |
| `scan [path]` | Find where code could use `saropa_dart_utils`: catalog rules plus the library match, together. `--repeated` adds repeated-code clusters. Formats: text, json, jsonl, sarif, md, html. |
| `libmatch [path]` | Only the library-match stage: code that copies a util implementation, with the exact call proposed. `--preset strict\|balanced\|loose`, `--include-unproven`, `--explain`, `--candidates kgram\|ulf\|both`, `--build-index`, `--derive-catalog`. |
| `dupes [path]` | Repeated code worth extracting into shared helpers (clone detection; needs no package). See [Repeated code](#repeated-code-dupes). |
| `fix [path]` | Apply rewrites (`--dry-run`, `--safety safe\|review`, `--rule`, `--limit`, `--undo`, provenance and git options). |
| `catalog` | `--list` rules, `--refresh` the generated reference entries and library index, `--embed` the built-in copy, `--verify --allow-exec` rule equivalence. |
| `init [dir]`, `exclude list\|add\|remove` | Write a starter `saropa_scan.yaml`; edit its `exclude:` list (comments and other lines are kept). |
| `explain <file>:<line>` / `explain <ruleId>` | Why a location is flagged, or what a rule does. |
| `why-not <ruleId> <file>:<line>` | Why a rule did not match somewhere (shows the first token that differs). |
| `explain-cluster <id>` | Why code blocks were grouped as one duplicate cluster. |
| `doctor` | Check SDK, catalog, config, excludes, cache, versions, library index, git and resource governance; `--json`, `--why-skipped <path>`. |
| `comments strip [path]` | Remove the `// saropa_scan:` comments that `fix` left at fixed sites (`--dry-run`). |
| `verify-provenance` | Check that scan commits still match what the tool recorded (`--strict` exits 1 on drift). |
| `revert` | `git revert` fix commits by `--run`, `--rule` or `--step` (history is kept). |
| `verify-equivalence --allow-exec` | Run a rule or an `--original`/`--replacement` snippet pair against sample inputs. |
| `stats` | Adoption score per file and package, trend, impact estimate (`--badge`, `--min-adoption`). |
| `heatmap` | HTML treemap of the project (area = lines, red = replaceable code). |
| `helpers` | Find project-local helper functions that re-implement a util. |
| `search <words>` | Find a util by intent (reads `CAPABILITIES.md`). |
| `tests` | Classify project tests against proposed replacements (report only; retarget and delete are not implemented). |
| `ci init\|check` | `init` writes a GitHub Actions workflow; `check` fails only on findings that are new relative to a baseline. |
| `hooks install\|uninstall` | Git pre-commit hook that scans only staged Dart files. |
| `share export\|rank` | Write an anonymous, hash-only summary of repeated code (nothing is uploaded); rank utils across summaries. |
| `upstream [util-id\|hash] --out dir` | Generate an upstream test pack for `saropa_dart_utils` (opt-in, scrubbed, never posted; needs `--consent` or user-level config). |
| `pr-description` | Draft a PR description and changelog entry from the last scan/fix run. |
| `watch` | Poll for file changes and print a one-line summary per change. |
| `ulf` | Prototype of the unified hash index (`index`, `stats`, `lookup`, `dupes`, `libmatch`, `fuzzy`, `collide`, `hit`, `scaling`); an experiment, not a supported workflow. |

### What `scan` does by default

- Catalog rules and library matching run together; findings from both are de-duplicated and findings that agree corroborate each other. Reports lead with "N opportunities to use saropa_dart_utils in M files". `--no-lib-match` (config `libMatch: false`) turns the library match off. `libmatch` runs it alone.
- `--repeated` (alias `--dupes`, config `scan.repeatedCode: true`) adds a second section with repeated-code clusters; tune it with the `dupes` options or the `dupes:` config section.
- Type-ambiguous rules (those marked `needsResolve`, such as `list.orEmpty` versus a `String` receiver) are checked automatically: a confirmed receiver type raises confidence, a provably different type drops the finding, an unresolved one keeps the low confidence and demotes a `safe` fix to `review`. `--no-resolve` turns this off; `--resolve` checks every typed rule, not just the ambiguous ones (slower; on the demo it drops the custom `Stack` false positive that the default check keeps).
- Verification is strict: a `safe` catalog rule stays `safe` only if the verification report proves it. `--lenient-verification` (config `strictVerification: false`) keeps unverified rules `safe`. The footer counts how many were downgraded.
- Version awareness: the scanner reads the project's `saropa_dart_utils` version from `pubspec.lock` (hosted, git, path, workspace, melos). Findings that need a newer util than the project locks carry `needsUpgrade: '>=x'` and the fix is still offered as `fix.requiresUpgrade`. `doctor --json` shows `projectUtilVersion`, `catalogUtilVersion`, `libindexUtilVersion` and `compatible`.
- Findings below confidence 0.5 are hidden and counted in the summary ("4 hidden low-confidence"); `--all` shows them, `--min-confidence N` sets your own threshold (and turns the default hiding off). Hidden type-ambiguous findings are counted separately ("N type-ambiguous findings hidden").
- JSON output (`-f json`) has `summary` (`total`, `filesScanned`, `fixable`, `bySeverity`, `byRule`, `utilsOpportunities`, `utilsOpportunityFiles`, `byUtil`, `needsUpgrade`, `repeatedCodeClusters`), `findings`, and top-level `saropaDartUtils`, `strictVerification`, `safeRulesDowngradedUnverified`, `hiddenTypeAmbiguous`.

### Repeated code (`dupes`)

`dupes` is useful with or without the package. Defaults: a block that repeats is reported at 2 occurrences when it is substantial (at least 8 statements or at least 60 tokens) and at 3 when it is small. Tune with `--min-occurrences-large`, `--min-occurrences-small`, `--large-block-statements`, `--large-block-tokens` (or `--min-occurrences` for all sizes), or the `dupes:` config section (`minOccurrencesLarge`, `minOccurrencesSmall`, `largeBlockStatements`, `largeBlockTokens`).

Other options: `--preset strict|balanced|loose|exploratory`, `--similarity` (default 0.85), `--min-statements` (default 6), `--min-tokens`, `--max-gap`, `--ignore-literals`, `--ignore-identifiers`, `--ignore-types`, `--call-order-insensitive`, `--cross-file-only`, `--include-tests`, `--no-boilerplate-filter`, `--sweep FROM:TO:STEP`, `--explain-pair a:1,b:2`, `--show-nested`, `--engine classic` (the only engine; `ulf` is reserved and refused). Findings carry a `stableId`; nested blocks appear in `related`.

Noise filters are on by default because real code is dominated by repeats nobody wants to extract: generated files (by name and header comment), test, example, fixture and translation material, data tables and declaration-only shapes, tiny expression clusters, boilerplate-sized mega clusters and single-file idioms. `--include-tests` and `--no-boilerplate-filter` relax two of them. When a cluster matches a util, the message says "saropa_dart_utils already has X".

Flags shared by `scan`, `fix`, `dupes` and `libmatch`:

| Flag | Meaning |
| --- | --- |
| `--progress jsonl\|bar\|none\|auto` | `jsonl` writes one JSON event per line to stderr (stdout stays the report): `start`, `progress` (`phase`, `done`, `total`, `file`, `elapsedMs`, `etaMs`, `cached`; at most 10 per second), `lock`, `throttle`, `done` (`summary`), `error`. `auto` (default) draws a single-line bar on a terminal and prints nothing otherwise. |
| `-j, --jobs auto\|N` | Worker isolates. `auto` (default) adapts to machine load; a number is used as given (`1` runs in-process). Output is identical for every N. |
| `--no-cache` | Neither read nor write `.saropa/scan/cache/`. |
| `--no-gitignore` | Do not honour `.gitignore` files (root, nested and `.git/info/exclude`). |
| `--exclude <glob>`, `--exclude-from <file>` | Extra exclude globs for this run. |
| `--max-file-bytes N` | Skip source files larger than N bytes (default 4 MiB; reported as "skipped: too large"). |
| `--lenient-verification` | See above. |
| Governor flags | See [Resource governor](#resource-governor). |

Exit codes: `0` clean, `1` findings at or above `--fail-on`, `2` error (bad option, missing path, empty catalog), `75` another scan holds the project lock or machine slot, `130` / `143` interrupted by SIGINT / SIGTERM (cache flushed, a final `done` event with `"cancelled": true` is emitted).

## Resource governor

The scanner is meant to run next to the Dart analysis server and saropa_lints without piling on. Defaults (details: `plans/scanner/research/15_resource_governance.md`):

- Single-flight lock per project (`.saropa/scan/scan.lock`) and one scan at a time per machine. `--lock wait` (default) waits 60 s and then exits 75; `fail` exits 75 at once (scan-on-save); `attach` reuses the other scan's finished result when it ran the same arguments; `off` disables the lock. `--lock-timeout`, `--max-concurrent-scans`.
- Low process priority (`--priority low`, nice 10 and best-effort I/O; `idle`, `normal`; `--no-priority-change`).
- `--jobs auto` starts with a small pool and scales down when other load, pressure-stall data or free memory (`--min-free-memory`, default 512 MB) say the machine is busy.
- `--max-cpu P` (duty cycling, approximate) and `--max-memory MB` (fewer workers; stops early and says "results may be incomplete" past 125 percent).
- Polite mode: when an analysis server or saropa_lints process is busy the scan uses one worker and sleeps between batches ("throttled because saropa_lints analysis is running"); `--defer-if-busy N` waits up to N seconds first. It only reads process lists; it never signals another process.

Verified on Linux: two simultaneous `scan --lock fail` runs on the same project, the second exits 75 with a message naming the holder. Not verified: macOS and Windows code paths (see [Known limitations](#known-limitations)).

## Configuration

`saropa_scan.yaml` (written by `init`). The project root is the nearest ancestor of the target that contains `saropa_scan.yaml` or `pubspec.yaml`. Paths are relative to the file; globs use `*` (no `/`), `**` (anything) and `?`. A file larger than 1 MB, or one that uses YAML anchors/aliases, is ignored with a message.

| Key | Default | Meaning |
| --- | --- | --- |
| `include` | every `.dart` under the target | Roots or globs to scan. |
| `exclude` | built-ins + yours | Built-ins: `.dart_tool`, `build`, `.saropa/scan`, `*.g.dart`, `*.freezed.dart`, `*.mocks.dart`. Your entries are added. |
| `severities` | none | Map `ruleId: info\|warning\|off`. |
| `ignore` | `[]` | Rule ids to disable. |
| `minConfidence` | `0.0` | Drop findings below this confidence. |
| `failOn` | `info` | `info`, `warning` or `none`: lowest severity that gives exit code 1. |
| `lowPriority` | tests, `integration_test`, `example`, `benchmark`, `tool` | Globs for low-priority code. |
| `lowPriorityMode` | `low` | `skip` (not scanned), `low` (info severity, confidence times the factor, so most of it falls under the 0.5 display threshold; fixes need review) or `normal`. |
| `lowPriorityFactor` | `0.5` | Confidence multiplier in `low` mode. |
| `libMatch` | `true` | Run the library-match stage in `scan` (`--no-lib-match` overrides). |
| `strictVerification` | `true` | `false` keeps `safe` rules that verification could not prove (`--lenient-verification`). |
| `scan.repeatedCode` | `false` | `true` adds repeated-code clusters to every scan (`--repeated`). |
| `dupes` | see below | `minOccurrencesLarge` (2), `minOccurrencesSmall` (3), `largeBlockStatements` (8), `largeBlockTokens` (60). |
| `catalog` | `[]` | Extra catalog directories (same JSON format as `assets/catalog`; they override rules with the same id and pattern). |
| `provenance` | see below | Comment, manifest and git options for `fix`. |

`provenance:` keys (command-line flags win):

| Key | Default | Meaning |
| --- | --- | --- |
| `comment` | `brief` | `off`, `brief` (one comment above each fixed site) or `full`. |
| `placement` | `above` | `above` or `eol` (end of line, used only where that is provably safe). |
| `manifest` | `true` | Write `.saropa/scan/provenance/<runId>.json`. |
| `git.enabled` | `false` | Commit applied fixes (also switched on by `--git`, `--branch`, `--commit-per`). |
| `git.branch` | off | `true` or a branch name; created before the fix. |
| `git.commitPer` | `run` | `rule`, `cluster` or `run`. |
| `git.allowDirty` | `false` | Allow unrelated local changes. |
| `git.sign`, `git.signKey` | `auto` | `auto` (follow git config), `always`, `never`. |
| `git.notes` | `true` | Write git notes under `refs/notes/saropa_scan`. |
| `git.commitManifest` | `true` | Force-add the manifest to the commit. |
| `git.coAuthors` | `[]` | `Name <email>` trailers. |

Suppress a finding with `// saropa_scan:ignore <ruleId>[, <ruleId>]` on the same or the previous line (no id suppresses every rule), or a whole file with `// saropa_scan:ignore-file <ruleId>`. The standard `// ignore: <ruleId>[, <ruleId>] -- reason` and `// ignore_for_file: <ruleId>` forms work for scanner rule ids too (a bare `// ignore:` suppresses nothing; ids of other tools are ignored).

Environment: `SAROPA_SCAN_CATALOG=<dir>` points at a catalog directory. Catalog lookup order is `--catalog-dir`, then `SAROPA_SCAN_CATALOG`, then `assets/catalog` next to the package, then the embedded copy. An explicitly named directory is never silently replaced. `SAROPA_SCAN_LOCK`, `SAROPA_SCAN_MAX_CONCURRENT` and `SAROPA_SCAN_PRIORITY` give defaults for the governor flags, `SAROPA_SCAN_CACHE_DIR` moves the per-user directory (machine slots, cache secret), and `SAROPA_SCAN_NO_SDK=1` forces the no-SDK type fallback (a test hook).

### State directory

Every run may write `.saropa/scan/` inside the scanned project: cache, run log, `last_run.json`, history, undo journals, provenance manifests, the lock and reports. Because that directory sits inside a repository you may not trust, every read and write goes through one gateway (`lib/src/state_dir.dart`): a symlinked `.saropa/scan`, a symlinked entry below it or a path that leaves the project root is refused (reads return nothing, writes are skipped), and writes are atomic. Cache entries carry an HMAC-SHA256 tag keyed by a per-user secret stored outside the repository (`state_secret` in the user cache directory), so a cache file committed to a repository is ignored rather than trusted. `--no-log` leaves the directory untouched on `scan` and `dupes`. These protections come from a security re-check (`plans/scanner/research/16_security_recheck.md`); that document predates the fixes and lists other open items, so read its status before treating the tool as hardened against a hostile repository.

## How matching works

Rules are templates written in Dart, for example `$1[0].toUpperCase() + $1.substring(1)`. The scanner parses each file, turns it into a canonical token stream, and looks for that template in it.

- Spacing, line breaks, comments and the names of local variables and parameters do not matter: `name[0].toUpperCase() + name.substring(1)` and `s [0]  .toUpperCase()+s.substring( 1 )` are the same code.
- A hole such as `$1` matches any operand expression; if the same hole appears twice it must match the same expression each time.
- Rules may carry guards (for example "the receiver is a plain identifier", "no null-aware access"); see [docs/RULE_AUTHORING.md](docs/RULE_AUTHORING.md).

Honest limits:

- Matching is syntactic. The scanner has no type information of its own, so it cannot always tell a `String` from a `List`, or your own class from a core one. Rules known to be type-ambiguous are checked by the analyzer (or by a syntactic proof when no SDK is found) and stay below the display threshold until the type is confirmed. Other rules are not checked unless you pass `--resolve`: on the bundled demo, a custom `Stack` class that defines `isNotEmpty` and `last` is still flagged as `list.lastOrNull` by a default scan and dropped by `scan --resolve`.
- The type check proves only what it can see: declared and literal types, core types without `pub get`, package types only after `dart pub get`. Chained calls and inferred `var x = foo()` stay unresolved; the finding keeps its low confidence and its fix drops to `review`.
- A finding means "this code looks like a re-implementation", not "this code is wrong". Review before applying anything; behaviour can differ on edge cases (empty strings, null, exceptions), which is exactly what the safety tiers describe.
- Clone detection (`dupes`) is structural and approximate; see [Known limitations](#known-limitations) for what it misses.

## Safety model

Every rule has a tier:

| Tier | Meaning | Applied by |
| --- | --- | --- |
| `safe` | Behaves the same as the original for all inputs of the receiver type, and this has been checked. | `fix` (default) |
| `review` | Same in normal use, differs on edge cases (empty, null, exceptions) or has not been proven. | `fix --safety review` |
| `unsafe` | Report only. | never |

Verification policy: the catalog ships with `verification.json` (and a readable `VERIFICATION.md`), produced by `catalog --verify --allow-exec`, which runs each rule's original and replacement on synthesised edge-case inputs against the real library. A rule declared `safe` is applied as `safe` only when the report proves it equivalent (`verified`, or `verified-extracted` for members that needed Flutter-only code removed); rules that diverged, errored, could not be verified or are missing from the report are shown and applied as `review`, with the reason in their notes ("safe not proven: ..."). This strict policy is the default. `--lenient-verification` (config `strictVerification: false`) keeps unverifiable `safe` rules safe; the footer says how many were downgraded when strict. Verification never upgrades a rule. In low-priority code, fixes are downgraded to `review` as well. Library-match findings are `safe` only when an inlining round trip reproduces the original code exactly (the finding says "Verified: inlining the util at this call site ...").

Coverage today (`assets/catalog/VERIFICATION.md`): of 250 declared-`safe` patterns, 246 are proven (179 verified, 67 verified-extracted) and 4 are unverifiable. Verification samples edge-case inputs; it is evidence, not a proof for all inputs.

Other protections:

- `fix --dry-run` prints the unified diff and changes nothing. Each applied run is journalled under `.saropa/scan/undo/` and `fix --undo [--run-id id]` restores the files. Fixes refuse symlinked or out-of-tree targets; a journal that tries to write outside the project is rejected.
- Provenance: by default each fixed site gets a one-line comment (`// saropa_scan: <rule> (was: <old code>) [<hash>]`, remove them later with `comments strip`) and a manifest records file hashes before and after. With `--git` / `--commit-per` / `--branch` the fixes become commits with `Saropa-Scan-*` trailers (and optional notes, signing, co-author). `verify-provenance` checks the recorded hashes against the current tree; `revert` uses `git revert`. What this proves: that a commit was produced by this tool and what the files looked like right after. What it does not prove: that the change is correct, that the tool's catalog was trustworthy, or that nobody edited the trailers (a rebase or squash can drop them). `verify-provenance` also reports "drift" when a later commit, including a later scan commit touching the same file, changed a recorded file.
- Nothing is executed by default. `catalog --verify` and `verify-equivalence` generate small Dart programs and run them; they refuse to run without `--allow-exec`. The child process gets a scrubbed environment (no inherited secrets, temporary HOME and working directory), output size limits and a hard timeout; extra imports given to `verify-equivalence --import` are limited to `dart:` core libraries and `package:saropa_dart_utils/...`. This is not an OS sandbox: network and filesystem are not isolated, so only run it on code you trust. The scanned project's `package_config.json` is never read unless you pass `--trust-repo-package-config`.
- `share export` writes only hashes and rounded counts (no source, paths or repository name) to a local file; nothing is uploaded. `--preview` shows exactly what would be written.
- Config and globs are bounded: oversized files, YAML anchors and pathological globs are rejected or matched in linear time.

## The catalog

The catalog is a set of JSON files under `assets/catalog/` (`catalog --list` prints the matchable rules). In the current build it holds 1524 entries: about 981 generated reference entries (documentation of public util members, never matched) and 543 matchable rules (526 `tokens`, 17 `regex`) across 256 distinct rule ids, written by hand in the `seeds*.json` files (including `seeds_dogfood.json`, 20 rules added after the real-code runs). By area (matchable entries): datetime 137, string 131, num 62, iterable 60, list 44, map 20, object 15, int 12, double 9, bool 8, hex 8, enum 7, url 6, and a handful each for validation, json, color, uuid, random, duration and others. The catalog targets `saropa_dart_utils` 2.0.0.

Next to it sits the library index `libindex.json` (1102 util members, built for 2.0.0, with a per-member `since` where known: heuristic, from changelog headings and git tags). It feeds the library match; `catalog --refresh` rebuilds it and `libmatch --build-index` writes one explicitly.

Embedded versus disk: the compiled executable and any run without a catalog on disk use the copy embedded in `lib/src/catalog/builtin_catalog.g.dart` (catalog, verification report and library index; regenerate with `catalog --embed`, `catalog --refresh`, or `dart run tool/gen_embed.dart`). A source checkout reads `assets/catalog/` directly. `scan` prints the catalog hash in its summary line so you can tell which copy was used. If you edit rules or the verification report, re-embed before compiling (a test compares the two copies). `catalog --list` ends with the verification summary (at the time of writing: 244 safe rules verified, 4 downgraded to review at load).

## Measured results and their caveats

All numbers are from this repository's own runs on 2026-12-01 and have the caveats stated. None of them is a guarantee for your code.

- Dogfood on 15 real open-source codebases (10 apps, 5 packages; 9,734 non-generated files, 1,873 kLOC), scanner built from this tree (`plans/scanner/DOGFOOD.md`, `DOGFOOD_FIXES.md`): at the default display tier the catalog found 0.72 findings per kLOC (apps 0.85, packages 0.33; the spread across apps is 20 to 1). That run was before the precision fixes and the auto-resolve default.
- Catalog precision: after the false-positive fixes, 95 percent (38 true, 0 false, 2 unsure) on a fresh random sample of 40 findings at confidence 0.5 or more, over five of those codebases. The labels were written by the same party that made the fixes, not by an independent reviewer, and 40 samples give about plus or minus 7 points. Before the fixes the same method gave 70 percent. Part of the gain is type-ambiguous rules moved below the display threshold, so some true hits are hidden until the type is resolved, not removed.
- Library match: the exact tier was right on 11 of 11 sampled findings (five of them in test code); the near tier was right on 2 of 22 before the fixes and is mostly silent or noisy on real apps (8 findings at the default preset in 1.87 million lines; 33 with `--preset loose --include-unproven`).
- `dupes`: precision was 4 of 40 (10 percent) before the noise filters; after them about 52 percent on a strict reading (a commit-message figure; the labelled sample is not archived in the repository).
- Verification: 246 of 250 declared-`safe` patterns proven (see above).
- Benchmarks, which are on planted copies produced by the same normalisation the detectors use, so they flatter the tools: library-match recall of mutated copies of util members is about 69 percent (member-correct, 403 members, 100 percent of suggested calls correct, 0 wrong `safe` fixes after manual triage), against 14 percent for the catalog rules alone (`plans/scanner/unified/07_ulf_benchmark.md`). Clone-detector recall on injected copies (this repo's `lib`, 12 per operator, about 23 samples per type, differences under 20 points are noise): type 1 46 percent, type 2 61 percent; whole functions 77 percent, partial blocks 32 percent; 0 decoy false positives. Type 3 was not measured in that run.

## Known limitations

- Platforms: only Linux has ever run this. The code for macOS and Windows (resource governor, process priority, paths) is written and its parsers are unit-tested on canned text, but never executed there. The CI workflow for three operating systems has been written, never seen running.
- VS Code extension ("Saropa Utils", `saropa.saropa-utils`): run once in a real extension host (code-server 1.105, headless), which found and fixed an activation crash. It has not run in desktop VS Code.
- Matching is syntactic unless a type is resolved (see "How matching works"). `--resolve` has been exercised on small projects only.
- Library duplicates are rare in well-factored code: the default library-match preset found 8 candidates in 15 real codebases. On the two Saropa repositories used for development almost every exact hit was a true duplicate, but those are the library authors' own tooling.
- The hash-based engines find copies, renamings and reformatting; they do not find a differently structured re-implementation of a util. On 40 hand-written re-implementations (early return versus ternary, loop forms, helper locals) they found 0 of 40 at the default preset (the catalog rules found 2). Reaching those needs canonicalisation work that is not done.
- `dupes` finds whole-function copies far better than partial blocks, and with the default filters it still reports things nobody wants to extract about half the time on real code.
- Several rules are one-token swaps (`?? []`, `isBetween`) that few people will import a library for; about a third of the real findings in the dogfood run were of that kind. A rule can also match only one clause of a longer `&&` chain; whole-chain matching is not built.
- Rules can propose replacing a util's own helper when you scan the library itself.
- `--max-cpu` is duty cycling, not a kernel cap; `--max-memory` sees the whole process.
- Execution (`catalog --verify`, `verify-equivalence`) has no network or filesystem isolation.
- Catalog changes must be re-embedded before compiling, or the executable uses older rules than `dart run`.

## FAQ and troubleshooting

**The compiled exe says "no matchable rules found" or exits 2.** It could not find a catalog. A current build embeds one; if you built an old executable, or a custom catalog directory is empty, set `SAROPA_SCAN_CATALOG=<dir>` or pass `--catalog-dir`. The scanner refuses to run with zero rules rather than report a false "clean".

**A finding I expected is not shown.** Try, in order: `scan --all` (it may be under the 0.5 confidence threshold, which is the normal case for tests and examples in `low` mode); check `lowPriorityMode` and `exclude`; `doctor --why-skipped <path>` (is the file excluded, gitignored or generated?); `why-not <ruleId> <file>:<line>` (shows the first token where the pattern diverges); `explain <file>:<line>` (closest rules).

**A finding is wrong (a custom class gets flagged).** Run `scan --resolve` (best after `dart pub get`), suppress with `// ignore: <ruleId>` or `// saropa_scan:ignore <ruleId>`, or add the rule to `ignore:`. Please report it; a wrong `safe` fix is treated as a bug.

**Exit code 1 in CI but I only want new findings.** Use `ci check` with a baseline, or `scan --baseline f --fail-on warning`. Most catalog findings are `info`, so `--fail-on warning` makes `scan` exit 0 unless you raised severities.

**Stale results after changing config or catalog.** The cache is keyed by file hash, tool version, catalog and findings-relevant config, so it invalidates itself; `--no-cache` bypasses it.

**`fix` refuses to commit.** With `--git` the working tree must be clean for the files being fixed (`--allow-dirty` permits unrelated changes) and git must be available.

**A second scan exits 75.** Another scan holds the project lock or the machine slot. Wait, use `--lock wait` with a longer `--lock-timeout`, or `--lock attach` to reuse its result.

**`search` says CAPABILITIES.md not found.** Run it inside this repository or pass `--capabilities <file>`.

## More documentation

- [docs/USER_GUIDE.md](docs/USER_GUIDE.md): day-to-day usage, baselines, CI, fix and undo.
- [docs/RULE_AUTHORING.md](docs/RULE_AUTHORING.md): writing and verifying catalog rules.
- [docs/ARCHITECTURE_OVERVIEW.md](docs/ARCHITECTURE_OVERVIEW.md): how the pieces fit.
- [demo/README.md](demo/README.md): the sample project with expected output.
- [bench/README.md](bench/README.md) (clone-detector injection benchmark) and [corpus/README.md](corpus/README.md) (run over pinned pub.dev packages).
- [CHANGELOG.md](CHANGELOG.md).
- [test/README.md](test/README.md): test tags. `dart test` runs the fast suite (about 45 s); `dart test -P all -j 1` runs everything including slow, exec, git and memory-heavy tests; `-P ci` is the CI preset.
- Design and plans: [`plans/scanner/`](../../plans/scanner/) (`ARCHITECTURE.md` is the contract, `STATUS.md` the current state, `ROLLOUT.md` the release plan).
- CI: `.github/workflows/scanner.yml` (analyze, test, build executables for Linux, macOS and Windows) and `extension.yml` for the VS Code extension in `extension/`, which shells out to this CLI.
