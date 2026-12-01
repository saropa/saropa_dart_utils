# saropa_scan "wow" features (WS-E)

Code: `tool/scanner/lib/src/wow/` (pure Dart, only `dart:*` imports; consumes/produces contract
Findings as `Map<String, dynamic>`). Tests: `tool/scanner/test/wow/`.
WS-A owns the CLI entry; the "CLI flag" column is the proposed wiring. Each module exposes plain
functions, so wiring is a one-liner per flag.

Status legend: **implemented+tested** = code exists and its tests passed under Dart 3.5.4 (see
"Verification" below). **Not wired** = not yet reachable from the `saropa_scan` binary (WS-A).

| # | Feature | File | CLI flag | Status |
|---|---------|------|----------|--------|
| 1 | Adoption score + trend | `adoption_score.dart` | `score [--history]` | implemented+tested, not wired |
| 2 | SARIF / GitHub annotations / baseline CI gate | `sarif_ci.dart` | `--format sarif\|github`, `--baseline f`, `ci-init` | implemented+tested, not wired |
| 3 | Pre-commit hook (staged files only) | `precommit.dart` | `hook install\|uninstall [--force]` | implemented+tested, not wired |
| 4 | Equivalence proof before "safe" | `equivalence.dart` | `fix --verify-equivalence` | implemented+tested, not wired |
| 5 | Reverse suggestions (new utils to add) | `reverse_suggest.dart` | `suggest-utils [--export f] [--merge a.json b.json]` | implemented+tested, not wired |
| 6 | Redundant local helper detection | `redundant_helpers.dart` | `helpers [--fix]` | implemented+tested (regex-based), not wired |
| 7 | Intent search over the catalog | `intent_search.dart` | `find "<query>" [--top N]` | implemented+tested, not wired |
| 8 | Impact estimates + PR description / CHANGELOG | `impact.dart`, `pr_description.dart` | `scan --impact`, `fix --pr-description f --changelog` | implemented+tested, not wired |
| 9 | Incremental content-hash cache + watch mode | `incremental_cache.dart` | `scan --cache`, `watch` | implemented+tested, not wired |
| 10 | Heatmap HTML treemap | `heatmap.dart` | `--format heatmap` | implemented+tested (visual layout not eyeballed), not wired |

Shared helpers: `common.dart` (FNV-1a hash, range/line helpers for Findings).

Considered but not chosen: stale-version / deprecated-util-usage migration across major versions
(needs a deprecation map generated from `@Deprecated` annotations in `lib/`; **designed only**: read
`pubspec.lock` for the pinned version, compare with the latest on pub.dev, and apply a rename table
`{oldSymbol -> newSymbol}` as `replaceable` findings with `safety: safe`). It is a good follow-up
because `CAPABILITIES.md` already flags deprecated members (e.g. `isNotNullOrEmpty`).

---

## 1. Adoption score + trend history
**What.** `adopted / (adopted + replaceable) * 100` per file, per package (first two path
segments) and overall. `adopted` = call sites of util members in files that import
`package:saropa_dart_utils/` (`countUtilUsages`); `replaceable` = `replaceable` Findings.
Snapshots are written to `.saropa_scan/history/adoption_<ts>.json`; `loadAdoptionTrend` returns the
series with deltas (corrupt snapshots skipped).
**Why.** A single number a team can put on a dashboard and watch rise; gives migration a goal and
makes regressions visible ("adoption -4.0 vs last").
**Limits.** Usage counting is name-based (no type resolution), so a same-named member from another
library inflates `adopted`.

## 2. SARIF + GitHub Actions + baseline gate
**What.** `toSarif` (SARIF 2.1.0 with stable `partialFingerprints`), `githubAnnotations`
(`::warning file=..,line=..::msg` with correct escaping), `createBaseline`/`gate`, and
`githubWorkflowYaml` (checkout, setup-dart, annotated scan, SARIF upload to code scanning).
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
**Limits.** Assumes the scanner supports `--files <paths...>` (to be added by WS-A). Husky /
`core.hooksPath` setups are not detected.

## 4. Behavioural equivalence check
**What.** For a candidate fix, `generateHarness` emits a standalone Dart program evaluating the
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
**Limits.** Regex/brace-matching, not AST (WS-A's normaliser should replace `_header` parsing);
rule table is a 5-entry seed set to be fed from the WS-A catalog. Imports for call sites in other
files go in `fix.addImports` of the one finding only.

## 7. Intent search
**What.** Parses `CAPABILITIES.md` (2,520 symbols) and builds a TF-IDF index (camelCase-aware
tokenizer, light stemming, stop words, a few synonyms, symbol name weighted x3, a coverage
multiplier). `find "truncate string with ellipsis"` returns `truncateWithEllipsis` first with its
import line.
**Why.** Discovery: people reimplement what they can't find.
**Limits.** Lexical, not semantic. Queries worded differently from the docs can miss (the sample
"trim and null if empty" does *not* surface `String.nullIfEmpty` in the top 4 on the real catalog;
"null if blank or only whitespace" does in the unit test corpus).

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
everything. `scanIncremental` rescans only changed files, prunes deleted ones and reports
`(rescanned, reused)`. `watchLoop` polls (default 1 s), skips unchanged snapshots and re-emits
merged findings.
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
are hidden on tiny cells. Layout was not visually inspected in a browser.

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
  (needs `../../CAPABILITIES.md`); it was exercised manually. Nothing is run through the real
  `saropa_scan` CLI; GitHub workflow/SARIF were not validated against GitHub's schema validator.
