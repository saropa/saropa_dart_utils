# saropa_scan "wow" wave 2 (ideation + ranking)

Builds on wave 1 (`tool/scanner/lib/src/wow/`: adoption score, SARIF/baseline, hook, equivalence harness,
reverse suggest, redundant helpers, intent search, impact/PR text, incremental cache/watch, heatmap) and the
dupes design (`plans/scanner/dupes/*`: clusters with `clusterId`, ROI, assurance, persisted decisions).
Research inputs: only CodeScene (hotspots = change frequency x low code health, from git history) was
retrievable via web search this session; Copilot Autofix / Sourcegraph Insights / Dependabot / Codecov badge
ideas below come from general knowledge, not fresh sources. `plans/scanner/research/` did not exist.
Ecosystem hooks: `saropa_lints` writes `reports/.saropa_lints/violations.json` (schema 1.0, documented in
VIOLATION_EXPORT_API.md) and has complexity rules; `saropa-log-capture` consumes that file and exposes a
signal-delta API and runtime-error logs; `saropa_drift_advisor` has query/schema diagnostics; `saropa-suite`
bundles them and defines cross-extension APIs; `CAPABILITIES.md` (2622 symbols) feeds the catalog.

## 1. Idea pool (39 listed here; 7 weaker ones cut: 3D city, bisect, auto-revert, sparkline lens, saved-minutes ticker, SEO page, notebook report)
Legend: [V]isual [A]utomation [I]ntelligence [Q]uality [D]X [E]cosystem. * = in top 15.
1. [Q]* Latent-bug finder: hand-rolled idiom diverges from util on an edge case, with harness evidence.
2. [V]* Duplication map: force graph / sunburst of clone clusters, node = cluster, size = ROI.
3. [V]* Diff theatre: animated before/after of a migration, per-hunk accept, with equivalence badge.
4. [D]* Ghost-text suggestion as you type: inline completion offers the util call when a known idiom starts.
5. [V]* Hover card: util doc, import, and "verified on N edge inputs" evidence table.
6. [V]* Adoption time-travel: replay adoption/clone count over git history (scan sampled commits).
7. [A]* Migration PR bot: one small PR per rule x folder x CODEOWNER, with PR text from `pr_description.dart`.
8. [A] Scheduled scan + drift alert (nightly; Slack/Teams if adoption drops or new clusters appear).
9. [A] Auto-split by CODEOWNERS (part of 7).
10. [A] Blame-aware reviewer picker (`git blame` on touched lines, most recent human author).
11. [A]* Rebase-safe re-apply: store a migration as rule+selector, not as a patch; re-run after rebase.
12. [I]* "The util you should have written": cross-repo clone clusters ranked, with a generated util skeleton + tests.
13. [I] Semantic search (embeddings) of own code for a snippet's util; wave-1 `find` is lexical.
14. [I]* Cross-repo duplicate detection across the user's Saropa repos (`--repos a b c`, shared hash format).
15. [I] Detect pasted StackOverflow / known-library code (needs a corpus; license-heavy; risky).
16. [I] License-aware clone flags (SPDX headers near clone; flag GPL snippets in MIT repo).
17. [Q]* saropa_lints bridge: show lint violations on the same lines as a finding; "fixing this also clears rule X".
18. [Q] Complexity drift: cyclomatic/nesting delta before vs after migration (saropa_lints thresholds).
19. [Q] Dead-code drift: helpers made unused by a migration are listed/deletable.
20. [Q] Test-gap hints: cluster/helper with no test referencing it; util already has tests = safer.
21. [Q] Perf hints: util is O(n) where hand-rolled is O(n^2) (needs benchmark corpus; only for curated rules).
22. [Q]* Null-safety footgun detector (subset of 1: `!`, `.first`, `int.parse`, `[]` on maybe-empty).
23. [D]* Onboarding wizard: `saropa_scan init --wizard` scans, shows score, picks safe rules, installs hook + CI.
24. [D] `watch` live TUI dashboard (wave-1 watchLoop exists).
25. [D] Terminal prompt segment (`saropa_scan prompt` prints `utils 78%`; cached, <20 ms).
26. [D]* GitHub PR check with inline `suggestion` blocks (only changed lines; safe findings).
27. [D] Slack/Teams weekly digest (Markdown from adoption history).
28. [D]* README badge + shareable report card (SVG/PNG, shields.io-style endpoint JSON).
29. [D] Tasteful gamification: streaks per package, "cleanup captain" of the month, no individual shaming.
30. [E] Anonymised opt-in upload of clone hashes -> issue/PR suggestions for saropa_dart_utils.
31. [E]* Rule/migration packs for other packages (deprecations of e.g. intl/collection: rename tables).
32. [E] Deprecation migration for saropa_dart_utils majors (designed in wave 1, `@Deprecated` map).
34. [V] Adoption leaderboard by package/team (opt-in, package-level only).
35. [D] "Util of the week" CodeLens: surfaces one unused-but-relevant util for the file you have open.
39. [I] Confidence learning: accept/reject history per rule tunes confidence and the default safety.
40. [I] Naming-aware extraction: propose util name/placement from the cluster's context and CAPABILITIES taxonomy.
41. [Q] Log-capture bridge: link a runtime exception in a captured log to a hand-rolled idiom that the util guards.
42. [Q] Drift-advisor bridge: flag hand-rolled SQL/date/JSON glue near Drift tables (only if util exists).
45. [A] `saropa_scan fix --interactive` TUI with per-hunk keys (cheap precursor to 3).

## 2. Ranking (wow 1-5, effort S<=3d M<=2wk L>2wk; builds-on-present = how much of it exists)
| Rank | Feature | Wow | Effort | Builds on present | Risk |
|---|---|---|---|---|---|
| 1 | Latent-bug findings (#1,#22) | 5 | M | equivalence.dart | med (false alarms) |
| 2 | Duplication map (#2) | 5 | M | heatmap.dart, dupes clusters | low |
| 3 | PR bot, small batches (#7,#9,#10) | 5 | L | pr_description, precommit, sarif_ci | high (auth, scale) |
| 4 | Diff theatre (#3,#45) | 4 | M | fix dry-run, equivalence | low |
| 5 | Hover card + ghost text (#4,#5) | 5 | L | catalog, extension | med (editor API) |
| 6 | PR check w/ suggestion blocks (#26) | 4 | S | sarif_ci | low |
| 7 | README badge / report card (#28) | 4 | S | adoption_score | low |
| 8 | Adoption time-travel (#6) | 4 | M | adoption history, incremental_cache | med (slow, git) |
| 9 | Util-you-should-write (#12,#14) | 4 | M | reverse_suggest | med (needs shared normaliser) |
| 10 | Lints bridge (#17) | 3 | S | violations.json | low |
| 11 | Onboarding wizard (#23) | 3 | S | precommit, ci-init, score | low |
| 12 | Rebase-safe re-apply (#11) | 4 | M | fix + baseline keys | med |
| 13 | Migration packs (#31) | 3 | M | catalog format | low (content-heavy) |
| 14 | Scheduled drift alerts (#8,#27) | 3 | S | adoption history | low |
| 15 | Anonymised flywheel (#30) | 4 | L | reverse_suggest exportShare | high (privacy, hosting) |

2x2 (wow vs effort):
```
            low effort (S)                     high effort (M/L)
 high wow   BADGE(7)  PR-CHECK(6)              LATENT-BUGS(1) MAP(2) PR-BOT(3) GHOST/HOVER(5) FLYWHEEL(15)
            LINTS-BRIDGE(10)*                  TIME-TRAVEL(8) UTIL-YOU-SHOULD(9) THEATRE(4) REAPPLY(12)
 lower wow  WIZARD(11) DRIFT-ALERTS(14)        PACKS(13)  [skip: 3D city, embeddings search, SO-paste, perf hints]
```
*Lints-bridge wow is modest alone, high when it feeds #1 ("this idiom is also lint X").

## 3. Top 15 in detail

### 1. Latent-bug findings ("you have a bug")
Pitch: the scanner doesn't just say "use `isNullOrEmpty`"; it says "your `x.trim().isEmpty` throws on null at
lib/a.dart:42, and the util returns true; here is the input that proves it". Value: moves the tool from chore to
safety net; reviewers act on bugs, not style. How: wave-1 harness already compares value, runtime type and
exception type over edge samples. New: a `diverges` verdict where the *original* throws or is wrong-looking (original
throws, util doesn't; original returns different answer on `' '`, NaN, empty list) becomes Finding `kind:
"wow:latent-bug"` with `evidence:[{input, original, util}]`. Rule-curated "footgun" set first: `.first/.last`, `int.parse`,
`!`, `list[0]`, `substring` bounds, `split(..)[1]`. Effort M. Risk: divergence != bug (original may be
intentionally strict) so severity stays info/warning and wording is "behaves differently on"; sample inputs are
evidence, not proof; harness takes ~0.5 s per case so batching is required. Depends on: harness batching, stable
`fix.verify` field in the Finding contract, type-aware receiver (resolved mode) to avoid false positives.
Demo: scan a sample app; terminal shows a red card "name.trim().isEmpty crashes on null (3 call sites); input: null ->
original: NoSuchMethodError, util: true", press Enter, fix applied.

### 2. Duplication map
Pitch: an interactive force-graph/sunburst of clone clusters; click a node, see the template with variable slots,
its occurrences, ROI and an "extract util" button. See `mockups/duplication_map.html` (fake data). Value:
managers and devs see debt, not a list. How: `clusters[]` envelope from `dupes` (clusterId, roi, similarity, files)
-> self-contained HTML (same approach as heatmap.dart: one string, no deps; SVG + small force sim) and a
webview panel in the extension reusing the same file. Effort M. Risk: layout of 500+ clusters (cap to top 150 by ROI,
cluster by folder); CSP rules in EXTENSION_STYLE. Depends on: dupes JSON schema v1 frozen. Demo: `saropa_scan dupes
--format map --open`; bubbles bloom, hover shows "9 copies, 14 lines each, saves ~126 lines", click opens diff.

### 3. Migration PR bot (small batches)
Pitch: runs weekly, opens PRs like "isNullOrEmpty: lib/features/auth (owner @team-a), 12 call sites" that are small
enough to review in two minutes. Value: migrations that actually land. How: GitHub Action (generated like
`githubWorkflowYaml`) runs `fix --safety safe --verify-equivalence`, groups edits by rule x folder x CODEOWNERS
entry, caps at N files/PR, pushes branches, `gh pr create` with `buildPrDescription`, reviewers from CODEOWNERS
then `git blame`. Effort L. Risk: high: tokens, branch noise (cap open PRs to 3), conflicts between batches
(sequential, re-scan after each merge), monorepo CODEOWNERS globs. Depends on: baseline keys, rebase-safe
re-apply (#12), `--files` flag. Demo: show repo with 3 open bot PRs, each 8 lines changed, green check "equivalence
verified 14/14 inputs".

### 4. Diff theatre
Pitch: `saropa_scan fix --theatre` opens a page that plays each rewrite as an animated before/after with the
equivalence table, keys to accept/skip per hunk. Value: trust; people approve what they watch. How: `fix` dry-run
edits + `oldText`/`newText` + equivalence verdicts -> static HTML with JS that applies accepted edit ids by
emitting a `decisions.json` the CLI consumes (no server needed). Effort M. Risk: low; accept-state must round-trip
safely (edits are staleness-checked via `oldText`). Demo: 20 hunks, press `a` 18 times in 30 s, `fix --apply decisions.json`.

### 5. Hover card + ghost-text suggestion
Pitch: type `if (s == null ||` and a ghost completion offers `s.isNullOrEmpty`; hover any util call to see doc,
import and "verified equivalent to your old idiom on 14 inputs". Value: prevents the duplicate being written;
the best moment to teach. How: extension `InlineCompletionItemProvider` + `HoverProvider` over the catalog JSON
(pattern -> replacement) matching on the partial line only for a curated high-precision subset; hover content from
CAPABILITIES. Effort L. Risk: inline completions fight Copilot/Dart LS; keep opt-in, low frequency; partial-AST
matching is fuzzy. Depends on: catalog emitting docs and verified-evidence summaries; extension daemon (a long-lived
`saropa_scan serve` to avoid process spawn per keystroke). Demo: type 6 characters, tab, done; hover shows evidence.

### 6. PR check with inline suggestion blocks
Pitch: any PR gets inline review comments with GitHub ```suggestion blocks for safe findings on changed lines only;
one click "Commit suggestion". Value: zero-install for reviewers, strong adoption driver. How: `sarif_ci` findings
filtered to the PR diff (`--changed-since base`), posted via the reviews API with `path/line/side`;
unsafe findings are comment-only. Effort S. Risk: low; rate limits and suggestion blocks only for contiguous
single-hunk edits. Demo: open a PR, within 40 s a review appears; click commit suggestion; check turns green.

### 7. README badge and report card
Pitch: `utils adoption 78%` badge (shields endpoint JSON committed to a gist/branch or generated SVG) plus a
shareable report card PNG/SVG (score, top 3 wins, lines saved). Value: visible, social, tiny to build. How:
`adoption_score` + `impact` -> `saropa_scan badge --out badge.json|svg`; CI step publishes it. Effort S. Risk: low;
the score is name-based so keep the "estimate" disclaimer. Demo: README with live badge that ticks up after merge.

### 8. Adoption time-travel
Pitch: scrub a slider through the repo's history and watch adoption, clone count and hotspots change; "the day
the team started using the utils". Value: storytelling for managers, retrospectives (CodeScene-style git history
analysis). How: sample N commits (weekly), `git worktree` or `git archive` per sample, incremental cache keyed
by content hash makes later samples cheap, append to `history/adoption_*.json` with commit sha -> HTML line chart
+ map scrubber. Effort M. Risk: wall-clock on big repos (offer `--max-samples 30 --since 1y`), old commits that
don't parse. Depends on: stable `catalog` fingerprint pinned to the *current* catalog for all samples. Demo: 20-s
animation of a repo's adoption going 12% -> 78%.

### 9. "The util you should have written"
Pitch: scans all your Saropa repos, shows the top clone clusters across them, and generates a util skeleton, doc
comment, test and the catalog entry so the next scan migrates them all. Value: closes the loop from finding to
library growth. How: `reverse_suggest` `exportShare`/`rankCandidates` merged across repos, plus naming heuristic
(#40), emits file under `lib/<category>/` and `test/`. Effort M. Risk: requires identical normaliser versions;
generated names need human review; privacy: share stays local by default. Demo: `suggest-utils --repos ../a ../b
--scaffold` creates `clamp_percent.dart` + test; rescan shows 17 replaceable sites.

### 10. saropa_lints bridge
Pitch: each finding lists lint rules on the same lines ("also clears `avoid_unsafe_collection_methods`"), and
complexity deltas show the migration lowers cyclomatic complexity. Value: ties the two products; makes the case
for fixing. How: read `reports/.saropa_lints/violations.json` (schema 1.0), join on file+range overlap; complexity
rules thresholds from METRICS_LINTS_INTEGRATION.md. Effort S. Risk: stale export (check mtime, as Suite does); line
shifts after edits. Demo: finding card shows "fixes 2 lint warnings, complexity 17 -> 12".

### 11. Onboarding wizard
Pitch: `saropa_scan init --wizard`: scan, show score and top 3 wins, choose rules to auto-fix, install hook, write
CI workflow, add badge, all in one 90-s flow. Value: time-to-first-delight. How: orchestrates existing
functions (score, installHook, githubWorkflowYaml, createBaseline). Effort S. Risk: low; never touch files
without confirmation. Demo: fresh repo -> score 41% -> baseline, hook, CI and badge installed.

### 12. Rebase-safe re-application
Pitch: your migration branch survives main moving: the tool re-runs the *rule* rather than conflict-resolving
the patch. Value: removes the main reason large migrations rot. How: persist `migration.json` (rule ids, scope,
selectors), `saropa_scan fix --reapply` after `git rebase` on conflict hunks drops our edits and reruns on
the new tree; baseline keys (not line numbers) match findings. Effort M. Risk: semantic drift between versions;
requires clean tree. Demo: rebase onto a main with 200 changed files; one command, zero conflicts.

### 13. Migration packs for other packages
Pitch: ship rule packs (`saropa_scan packs add intl-deprecations`) that rewrite deprecated APIs of popular packages,
with equivalence checks. Value: broadens audience beyond saropa_dart_utils users. How: same catalog JSON format,
`importSymbols`, rename tables; harness needs the target package resolvable. Effort M (content heavy). Risk:
maintenance burden and wrong rewrites across versions; version gating from `pubspec.lock`. Demo: pin `pkg 2.x`,
scan reports 40 deprecated calls, fix.

### 14. Scheduled scans, drift alerts, digests
Pitch: nightly CI compares adoption/clone counts to the last snapshot and posts "+3 new hand-rolled idioms in
payments/" to Slack/Teams. Value: keeps the gains. How: scheduled workflow, `loadAdoptionTrend`, webhook POST of a
Markdown digest. Effort S. Risk: low; alert fatigue (thresholds). Demo: a Slack message with sparkline emoji bar.

### 15. Anonymised community flywheel
Pitch: with explicit consent, repos upload clone hashes; the saropa_dart_utils maintainers see "this 8-line pattern
appears in 214 repos" and the bot opens an issue/PR for the util. Value: library grows from real demand. How:
`exportShare` (hash, counts, no code) to an endpoint; maintainers' dashboard ranks via `rankCandidates`.
Effort L. Risk: high: privacy/trust, hosting, hash-only means no snippet to implement (need an opt-in snippet
tier), requires normaliser versioning. Demo: dashboard row "pattern #a41f: 214 repos" -> "Create issue".

## 4. Recommended build order
1. #7 badge, #6 PR check, #10 lints bridge (S each; ship in a week; visible, low risk, use only wave-1 + exports).
2. #1 latent bugs on the curated footgun set (the single most compelling story; unlocks marketing).
3. #2 duplication map (needs dupes JSON frozen; mockup done) and #4 diff theatre (shares HTML/JS plumbing).
4. #11 wizard + #14 drift alerts (glue; polishes adoption path).
5. #8 time-travel (reuses incremental cache + map UI), #9 util-you-should-write.
6. #12 rebase-safe re-apply, then #3 PR bot (needs 12 + reliable `--files`/baseline).
7. #5 hover/ghost text (needs `serve` daemon), #13 packs, #15 flywheel last (trust and hosting decisions).

## 5. Architecture decisions these depend on (flag to WS-A/B/C)
- Freeze Finding `evidence[]` and `fix.verify` fields; add `clusters[]` envelope schema v1.
- Batch equivalence harness (one process, many cases); resolved-mode option for receiver types.
- `saropa_scan serve` (JSON-RPC over stdio) for editor-latency features.
- `--files`, `--changed-since`, and commit-sha tagging of history snapshots.
- Normaliser/catalog version stamp in every exported hash (cross-repo features are invalid without it).
- Honest caveat: all wave-1 modules are still unwired and the visual output was never eyeballed; wiring them
  into the CLI is a prerequisite for every demo above.
