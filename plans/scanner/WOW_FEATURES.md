# saropa_scan "wow" features (WS-E)

Code: `tool/scanner/lib/src/wow/` (pure Dart, only `dart:*` imports; consumes/produces contract
Findings as `Map<String, dynamic>`). Tests: `tool/scanner/test/wow/`.
Wiring: `tool/scanner/lib/src/commands/group_wow.dart` registers the subcommands below; each lives
in `tool/scanner/lib/src/commands/wow_*.dart` and calls the module. Command tests:
`tool/scanner/test/commands_wow/`.

Status legend: **implemented+tested** = module code exists and its tests passed under Dart 3.5.4 (see
"Verification" below). **wired** = reachable as the `saropa_scan` subcommand shown, which calls the
module; command-level tests exist in `test/commands_wow/`. Anything the originally proposed wiring
had that does not exist is listed in the Status cell.

| # | Feature | File | Invocation | Status |
|---|---------|------|------------|--------|
| 1 | Adoption score + trend | `adoption_score.dart` | `stats [--record] [--history] [--badge f] [--top N] [--min-adoption PCT] [--files-from f] [--json]` | implemented+tested, wired |
| 2 | SARIF / GitHub annotations / baseline CI gate | `sarif_ci.dart` | `ci init [--workflow f] [--dart-version v] [--dry-run] [--force]`; `ci check [--baseline f] [--write-baseline f] [--fail-on info\|warning] [--annotations] [--files-from f]` | implemented+tested, wired, partly: `ci check` calls `createBaseline`, `gate`, `githubAnnotations`; `ci init` writes a workflow from the command's own `ciWorkflowYaml` (not `githubWorkflowYaml`); no command calls `toSarif` (SARIF comes from the separate `scan --format sarif` in `report/report.dart`). Extra options: `--json`, `--exe`, `--tool-dir`. Proposed `--format sarif\|github` and `ci-init` do not exist; `ci init`/`ci check` replace them |
| 3 | Pre-commit hook (staged files only) | `precommit.dart` | `hooks install\|uninstall [--force] [--command c]` | implemented+tested, wired. Proposed `hook` is named `hooks` |
| 4 | Equivalence proof before "safe" | `equivalence.dart` | `verify-equivalence --allow-exec (--rule id \| --original e --replacement e) [--type T] [--param n] [--package-root d] [--timeout s]` | partly wired: standalone command calls `generateHarness`/`runEquivalence`; `applyVerdict` is not called by any command and `fix --verify-equivalence` does not exist, so `fix` safety is not gated |
| 5 | Reverse suggestions (new utils to add) | `reverse_suggest.dart` | `share export [--output f] [--preview] [--repo-name n] [--pepper-file f] [--from-findings f]`; `share rank <files...> [--k N] [--limit N] [--local-findings f]` | implemented+tested, wired (`share export` calls `exportShareV2`; `share rank` calls `rankShares`, not `rankCandidates`; extra option `--json`; proposed `suggest-utils` is `share`) |
| 6 | Redundant local helper detection | `redundant_helpers.dart` | `helpers [--json] [--output f]`, then `fix --from-findings f` to apply | implemented+tested (regex-based), wired. No `--fix` flag; `helpers` only emits findings |
| 7 | Intent search over the catalog | `intent_search.dart` | `search "<query>" [--top N] [--capabilities f] [--json]` | implemented+tested, wired. Proposed `find` is `search` |
| 8 | Impact estimates + PR description / CHANGELOG | `impact.dart`, `pr_description.dart` | `stats` (prints impact); `pr-description [--output f.md] [--changelog] [--from-findings f] [--lib-version v] [--version v] [--date d] [--json]` | implemented+tested, wired. Proposed `scan --impact` and `fix --pr-description` do not exist |
| 9 | Incremental content-hash cache + watch mode | `incremental_cache.dart` | `watch [--interval ms] [--max-cycles N] [--json]` (cache file `.saropa/scan/watch_cache.json`) | implemented+tested, wired: `watch` uses `IncrementalCache` (`findingsFor`/`changed`/`store`/`prune`/`save`) with its own polling loop; `watchLoop` and `scanIncremental` are not called by any command. Proposed `scan --cache` does not exist; `scan` uses its own `lib/src/cache.dart` |
| 10 | Heatmap HTML treemap | `heatmap.dart` | `heatmap [--output f.html] [--title t] [--json]` | implemented+tested (visual layout not eyeballed), wired. Proposed `--format heatmap` does not exist |

Shared helpers: `common.dart` (FNV-1a hash, range/line helpers for Findings).

Considered but not chosen: stale-version / deprecated-util-usage migration across major versions
(needs a deprecation map generated from `@Deprecated` annotations in `lib/`; **designed only**: read
`pubspec.lock` for the pinned version, compare with the latest on pub.dev, and apply a rename table
`{oldSymbol -> newSymbol}` as `replaceable` findings with `safety: safe`). It is a good follow-up
because `CAPABILITIES.md` already flags deprecated members (e.g. `isNotNullOrEmpty`).

---

## 1. Adoption score + trend history
**What.** Run via `stats`. `adopted / (adopted + replaceable) * 100` per file, per package (first two path
segments) and overall. `adopted` = call sites of util members in files that import
`package:saropa_dart_utils/` (`countUtilUsages`); `replaceable` = `replaceable` Findings.
Snapshots (`stats --record`) are written under `.saropa/scan/history`; `loadAdoptionTrend` returns the
series with deltas (corrupt snapshots skipped).
**Why.** A single number a team can put on a dashboard and watch rise; gives migration a goal and
makes regressions visible ("adoption -4.0 vs last").
**Limits.** Usage counting is name-based (no type resolution), so a same-named member from another
library inflates `adopted`.

## 2. SARIF + GitHub Actions + baseline gate
**What.** `toSarif` (SARIF 2.1.0 with stable `partialFingerprints`), `githubAnnotations`
(`::warning file=..,line=..::msg` with correct escaping), `createBaseline`/`gate`, and
`githubWorkflowYaml` (module function, not called by any command; `ci init` writes the equivalent `ciWorkflowYaml` from `wow_ci.dart`: checkout, setup-dart, `scan --format sarif`, SARIF upload to code scanning).
The baseline key is `ruleId + file + hash-or-normalised-snippet`, **not** the line number, and is
a multiset, so inserting code above a known finding doesn't make it "new", while an extra copy is.
**Why.** Adoptable on a legacy repo on day one: accept today's findings, fail only on new ones.
**Limits.** Workflow YAML is generated text; it has not been run on GitHub.

## 3. Pre-commit hook
**What.** `installHook` writes `.git/hooks/pre-commit` (POSIX sh) that lists staged `.dart` files
(`git diff --cached --diff-filter=ACM -z`) and passes only those to the scanner. It carries a marker
comment and **never overwrites a foreign hook** without `--force`; `uninstallHook` only removes
ours. `stagedDartFiles` takes an injectable git runner.
**Why.** Scans in milliseconds and stops new hand-rolled code at the source.
**Limits.** The hook calls `scan --files-from <list>` when the installed scanner supports it, else scans
staged files one by one. Husky / `core.hooksPath` setups are not detected.

## 4. Behavioural equivalence check
**What.** For a candidate fix, `generateHarness` (via `verify-equivalence`) emits a standalone Dart program evaluating the
original expression and the util replacement over edge-case samples per type (null, empty,
whitespace, Unicode, NaN, ...), comparing value, runtime type and thrown exception type.
`runEquivalence` executes it; `applyVerdict` sets `fix.safety` to `safe` only on proof, downgrades
to `review` on any mismatch or when the harness cannot run, and never upgrades `unsafe`.
**Why.** Turns "this probably is the same" into evidence. Example the tests exercise:
`x == null || x.isEmpty` vs `x == null || x.trim().isEmpty` diverges on `' '` and `'\n'`.
**Limits.** Evidence, not a proof: only the sample inputs are checked. The replacement expression
must be self-contained (for real util calls the case needs `imports: [package:saropa_dart_utils/...]`
and a package-resolvable run location, which tests don't cover). One `dart` process per case
(~0.5 s); batch cases into one harness if throughput matters.

## 5. Reverse suggestions
**What.** `exportShare` reduces `duplicate`/`near-duplicate` Findings to
`{hash, occurrences, files, loc}` plus a salted hash of the repo name: no code, no paths, no snippets.
`rankCandidates` merges shares from many repos; score = `3*repos + ln(1+occurrences) +
0.5*ln(1+loc)` so cross-project repetition dominates. Snippets are attached only for hashes seen
locally.
**Why.** Tells maintainers which util to write next, backed by real demand.
**Limits.** Hash equality needs all repos scanned with the same normaliser/catalog version. No
network upload is implemented; sharing is by exchanging JSON files.

## 6. Redundant local helpers
**What.** Finds functions (block or arrow body) whose whole normalised body (params renamed,
whitespace/`return`/`;` stripped) matches a rule, e.g. `bool isBlank(String? s) => s == null ||
s.isEmpty`. The Finding covers the whole function; the fix deletes it and rewrites simple
single-identifier call sites across all given files to the util (`isBlank(name)` ->
`name.isNullOrEmpty`). If any use can't be redirected (tear-off, complex argument) the fix is
downgraded to `review` and `unredirectedUses` says how many.
**Why.** Removes the *definition*, not just call sites, which per-expression matching never does.
**Limits.** Regex/brace-matching, not AST (a real normaliser should replace `_header` parsing);
rule table is a 5-entry seed set. Imports for call sites in other
files go in `fix.addImports` of the one finding only.

## 7. Intent search
**What.** Parses `CAPABILITIES.md` (2,520 symbols) and builds a TF-IDF index (camelCase-aware
tokenizer, light stemming, stop words, a few synonyms, symbol name weighted x3, a coverage
multiplier). `search "truncate string with ellipsis"` returns `truncateWithEllipsis` first with its
import line.
**Why.** Discovery: people reimplement what they can't find.
**Limits.** Lexical, not semantic. Queries worded differently from the docs can miss. On the real
catalog, "trim and null if empty" ranks `String.nullIfEmpty` first (score 2.21; Map and List variants
2.07 and 2.04), pinned by a regression test in `tool/scanner/test/wow/intent_search_test.dart`.

## 8. Impact estimates + PR description
**What.** Per finding: lines saved (span minus replacement lines), decision points removed
(`if/for/while/case/catch/&&/||/??/?:`), minutes saved (0.25/LOC + 1.5/decision point, floor 0.5);
cluster impact for extracting duplicates. `buildPrDescription` renders a Markdown PR body (impact,
per-rule table, new imports, reviewer checklist, optional attribution trailer) and
`buildChangelogEntry` a Keep-a-Changelog entry.
**Why.** Justifies the migration to reviewers/managers; saves writing the PR by hand.
**Limits.** The constants are heuristics and are labelled "estimates".

## 9. Incremental cache + watch mode
**What.** `IncrementalCache` is keyed by `length:fnv1a64(content)`, so touching a file or switching
branches does not trigger rescans, and a different `fingerprint` (tool/catalog version) invalidates
everything. `watch` drives the cache directly (changed files rescanned, deleted ones pruned); the module's
`scanIncremental` and `watchLoop` are tested but not called by the command. Polling default 1 s.
**Why.** Makes scan-on-save in VS Code (WS-D) and CI re-runs near-instant.
**Limits.** Findings that depend on *other* files (cross-file clones, redundant-helper callers)
must be recomputed globally; only per-file findings should go through this cache. FNV-1a is
non-cryptographic (collision risk is negligible for change detection but not zero). Polling, not
OS file events.

## 10. Heatmap HTML
**What.** Self-contained HTML treemap (slice-and-dice, alternating direction), area = LOC,
fill = share of LOC covered by `replaceable` findings (green -> red, union of lines so overlaps are
not double counted), tooltips with exact numbers, dark-mode aware, names HTML-escaped.
**Why.** Shows at a glance which folders carry the migration debt.
**Limits.** Slice-and-dice produces thin rectangles for very uneven trees; not squarified. Labels
are hidden on tiny cells. Layout was not visually inspected in a browser. Structural check of a
generated report (not viewed in a browser; Chrome extension unavailable): 851 of 1327 leaves
unlabeled, 66 leaves under 0.3% of parent width/height, small top-level folders (e.g. `scripts`,
`example`) render as slivers, dark mode themes only body background/text, and the page header
replaceable count (334) differs from the report summary (299).

---

## Verification (what actually ran)
- Dart SDK 3.5.4 installed into the session scratchpad from storage.googleapis.com.
- `tool/scanner/pubspec.yaml` did not exist, so the modules were verified in a scratch package
  (`saropa_scan`, deps: `test`, `lints`) with `lib/src/wow` and `test/wow` symlinked to the real
  directories. WS-A's files were not touched.
- `dart analyze` (package:lints/recommended): no issues. `dart test test/wow`: 39 tests passed
  (3 consecutive runs, including the polling watch-loop test and tests that really spawn `dart` for
  the equivalence harness and `sh -n` for the hook script).
- Not verified: the real-catalog intent-search test self-skips unless run from `tool/scanner`
  (needs `../../CAPABILITIES.md`); it was exercised manually. Command-level tests for the wired subcommands live in
  `tool/scanner/test/commands_wow/` and were not re-run for this edit; GitHub workflow/SARIF were not validated against GitHub's schema validator.
