# 11 - Users, journeys, product priorities

Scope: the user side of saropa_scan. Inputs: real CLI `--help` and README (scratch copy), prior art (web search, thin; see Sources).
Premise: trust is the product. A scanner that suggests one wrong rewrite loses the user for good.

## 1. Personas

| # | Persona | Jobs-to-be-done | First 5 minutes | Trust requires | Deal-breakers | Key capability | Surface |
|---|---|---|---|---|---|---|---|
| P1 | Solo Flutter dev adopting saropa_dart_utils | "Tell me where I hand-rolled what the lib does; swap it safely." | `dart pub add`, run `scan`, read 10 findings, accept 1-2 fixes | Fix is tiny, shown as diff, undoable, compiles | Needs config before first result; dozens of "info" low-confidence hits; wrong replacement | Zero-config scan + `fix --dry-run` + undo | CLI, then VS Code quick-fix |
| P2 | Team lead, CI gate on 500k LOC | "Block NEW debt, never block on old debt; stay fast and deterministic." | Adds job to CI, `--write-baseline`, sees green, then a red PR | Same input -> same output; baseline diff reviewable; scan < few min cached | Flaky exit codes, unstable finding IDs, full-repo scan per PR, crash = red build | Baseline + `--changed-since` + SARIF + stable fingerprints | CI (GitHub Action), CLI |
| P3 | Library owner mining users' code for NEW utils | "Which hand-written snippets repeat across many repos? Rank by frequency and safety." | Runs `dupes` over a corpus of repos, reads ranked clusters | Clusters are real (not boilerplate), counts are reproducible, privacy respected | Clones from generated code; no way to see a representative; leaking user source | `dupes` + cluster exemplar + corpus aggregation (anonymised) | CLI, JSON/HTML report |
| P4 | Consultant auditing client repo, read-only, no execution | "Produce an evidence-backed report without running or modifying client code." | Points tool at a checkout; wants a PDF/HTML | Provably no writes, no network, no code execution (no build_runner, no plugins) | Tool writes `.saropa_scan/` into the repo; fetches catalog online; runs repo Dart code | `--read-only` / `--output-dir`, offline mode, md/html report | CLI, HTML/MD |
| P5 | Dev on huge legacy codebase, incremental migration | "Migrate 3,000 call sites over months in reviewable slices." | Scan, sees 4,000 findings, panics; wants "just 20 safe ones in one folder" | Each commit is one rule in one area; behaviour-preserving class labelled; tests still green | Giant unreviewable diff; fix mixes rules; no resume | Rule-by-rule, path-scoped, `fix --limit`, safe/review tiers, undo | CLI, VS Code, PR bot |
| P6 | PR-review bot (automation) | "Comment only on lines the PR touched, with a one-click suggestion." | Receives diff + base ref; must finish in seconds | Deterministic JSON/SARIF; line-accurate; idempotent comments; no secrets needed | Slow cold start; comments on untouched lines; duplicate comments on re-push | `--changed-since`, jsonl, SARIF, suggestion patches, noise budget | CI, GitHub API |

## 2. End-to-end journeys (install -> scan -> triage -> fix -> commit -> review -> CI -> ongoing)

J1 Solo dev, happy path: add dev dep -> `scan` (zero-config, finds pubspec/lib) -> sees ranked top 10 -> `fix --dry-run` -> `fix` -> `dart analyze`/tests -> commit -> done.
  Friction: no summary of "what to do next"; `fix` mentions "WS-C" internals; info-level noise first. Requirement: first-run summary ("12 findings, 5 safe-fixable; run `fix --dry-run`"), sort safe+high-confidence first.
J2 Solo dev, wrong suggestion: sees `orDefault(null)` or `.orEmpty()` on `m.group(1)` flagged "receiver type unverified" -> loses trust. Requirement: `explain <ruleId|file:line>` (why matched, what is assumed, how to suppress), hide low-confidence by default, a visible noise budget (cap shown, rest summarised).
J3 Team lead, CI gate: install in CI -> first run red with 4,000 findings -> `--write-baseline` committed -> gate goes green -> PR adds new finding -> red with SARIF annotation -> dev fixes -> green.
  Friction: baseline file format/ownership unclear; baseline drift; cold scan slow. Requirement: `baseline create|update|prune`, fingerprints stable across line moves, cache restore in CI docs, `--fail-on` default sensible (new-only).
J4 Legacy migration: scan -> per-rule histogram -> `fix --rule string.orEmpty --safety safe path/feature_x --limit 30` -> one commit per rule+dir -> PR -> reviewer sees only one pattern -> merge -> repeat weekly; baseline shrinks.
  Friction: no `--limit`, no path-scoped fix report, no "remaining by rule" trend. Requirement: `status` (burn-down vs baseline), commit-message template, resume.
J5 Owner mining: run `dupes` per repo, aggregate JSONL -> rank clusters by occurrences x statements -> open exemplar -> promote to new util. Requirement: stable cluster IDs, exemplar + all locations, anonymise mode (hash paths), "already in lib?" cross-check against catalog.
J6 Consultant: checkout -> `scan --read-only --format html -o report.html` -> deliver. Requirement: guaranteed no writes in the target tree (default log dir under `$XDG_CACHE_HOME`, not repo), `--offline`, report states tool/catalog version and confidence legend.
J7 PR bot: on PR event -> `scan --changed-since origin/main --format sarif` -> upload to code scanning / post review comments with suggestion blocks -> on re-push, update not duplicate. Requirement: SARIF with `partialFingerprints`, `--format github` (annotations) or `--format suggestions`, idempotent comment keys.
J8 Ongoing/upgrade: library releases new utils -> `catalog --refresh` -> new rule hits appear only as "new since last run" -> optional weekly scheduled PR (Renovate-style "update PR": batch of safe fixes, one rule per PR). Requirement: catalog versioning, "new rules" changelog in output, scheduled-run recipe.

## 3. Prior art: how others onboard and keep trust
- DCM (Dart Code Metrics): `analyze` with CI reporters (a GitHub reporter option exists in the 4.0 notes), config in analysis_options, paid key for CI; opinionated rule presets. Lesson: presets (recommended/strict) beat per-rule config at first run. Community tools (dallow, dartrics) show the baseline/snapshot pattern: commit a baseline, fail only on new findings, SARIF with fingerprints.
- SonarLint/SonarQube (from general knowledge; the search returned nothing on it): "connected mode" syncs rules with the server; "new code" period focuses on the changed lines (clean-as-you-code); each issue has a "Why is this an issue?" panel with compliant/noncompliant examples; false-positive can be marked in one click. Lesson: explain-why per finding + new-code-only gate.
- Dependabot/Renovate (general knowledge, not verified by search): Renovate opens a single onboarding PR with a config file and a preview of what it will do before anything changes; both limit open PRs (rate limits), group updates, and show changelogs/compatibility in the PR body. Lesson: onboarding PR + dry-run preview + concurrency cap = a built-in noise budget.
Sources: [dart-code-metrics fork](https://github.com/fryette/dart-code-metrics), [DCM 4.0 notes](https://medium.com/wriketechclub/dart-code-metrics-4-0-commands-monorepo-support-and-new-rules-e7f381692eb5), [Codemagic DCM](https://docs.codemagic.io/integrations/dcm-integration.md), [dartrics](https://pub.dev/packages/dartrics/versions/1.2.0), [dallow](https://pub.dev/documentation/dallow/latest/).

## 4. Success metrics (instrument locally, opt-in telemetry only)
| Metric | Target | Why |
|---|---|---|
| Time to first accepted fix (install -> committed fix) | < 5 min median | activation |
| Fix acceptance % (applied and kept after 7 days / proposed), by rule and tier | safe >= 90%, review >= 50% | trust; rules < 30% auto-demoted |
| False-positive rate (user ignore/suppress/undo per shown finding) | < 5% default view | noise budget |
| Behaviour-regression rate of safe fixes (tests/analyzer red after fix) | 0 tolerated; each = P0 | trust |
| Scan time per 100k LOC (cold / warm cache / changed-only) | < 60 s / < 5 s / < 10 s on 4 cores | CI viability |
| Crash-free scans (and "partial result with warning" rather than abort) | >= 99.9% | CI gate cannot flake |
| Determinism: identical output across `-j` and runs | 100% | review + baselines |
| CI baseline adoption (repos with baseline + gate on) | tracked | retention |

## 5. Roadmap
- NOW (adoption blockers): zero-config first run and first-run summary; `doctor`; `explain`; hide low-confidence by default; safe-tier fixes with `--dry-run` and undo (exists; surface it); read-only mode and log dir outside repo; baseline works end-to-end; SARIF with fingerprints; actionable errors and non-masked exit codes.
- NEXT (team scale): GitHub Action + code-scanning upload; PR-comment/suggestion mode (idempotent); `baseline update|prune`, `status` burn-down; `fix --limit` and per-rule/per-dir commits; VS Code extension with quick-fix, "explain" hover and undo; presets (`recommended`, `strict`, `migration`); onboarding wizard (`init --interactive`).
- LATER (growth): corpus mining workflow for `dupes` with anonymised aggregation and cluster promotion to new util; scheduled "migration PR" bot (Renovate-style, one rule per PR, PR cap); learned rule demotion from acceptance data; team dashboard; type-resolved matching (kills "receiver type unverified" class).

## 6. Explicit non-goals
Not a general linter or formatter (no style rules); not a replacement for `dart analyze`/DCM; no auto-applying `review`-tier fixes without a human; no source upload or cloud scan by default (offline-first); no autonomous LLM-written rewrites in the fix path (suggestions only, labelled); no execution of target-repo code (no build_runner, no plugin loading from scanned code); no support for non-Dart languages; no IDE other than VS Code in v1; no gating on legacy findings.

## 7. Real-CLI review (scratch copy of tool/scanner, dart run bin/saropa_scan.dart)
Observed: no-arg and `--help` print the same text; unknown command prints the error then the full help (good) but exit code unverified; `doctor` does not exist; `fix` description says "(WS-C)", `dupes` says "(WS-B)" (internal workstream names leak); `dupes --min-statements` etc. have no help text; `scan --help` lacks the `[path]` default and examples; low-confidence `string.orEmpty` on `m.group(1)` floods the default text output; multi-line replacement strings are printed in full on one finding; `orDefault(null)` suggestion looks semantically wrong; README is a flag dump with "contract v2" jargon and no quick-start; nonexistent path prints a bare "Path not found" line.

## 8. Fifteen concrete UX fixes
1. Add `saropa_scan doctor`: Dart SDK version, catalog version/age, config found, cache dir writable, git available, `.gitignore` has `.saropa_scan/`, jobs count; exit 2 on blockers.
2. README quick-start first (3 commands, sample output, what "safe/review" mean); move flag tables and "contract v2" below.
3. Remove "WS-B/WS-C" from help strings; use plain verbs ("Apply suggested fixes", "Find repeated code").
4. Give every `dupes` option a help line and unit (statements, count, 0-1 similarity); add `--min-confidence` parity.
5. Default text output: hide findings below confidence 0.8 and say "N low-confidence hidden (--min-confidence 0 to show)".
6. Print a summary footer on every run: counts by severity, safe-fixable count, hidden count, files, duration, and the exact next command.
7. Truncate long replacement text in text format (first 2 lines + "..."); full text only in json/diff.
8. Add `saropa_scan explain <ruleId>` and `explain file:line` (why it matched, assumptions, example, suppress syntax).
9. Group text output by rule, sorted by (safe-fixable, confidence, count); `--group-by file|rule`; `--limit N` with "show more" hint.
10. `fix` safety UX: default to `--dry-run` preview when stdout is a TTY and no `--yes`; print the undo command (`fix --undo --run-id X`) after every apply; also `fix --limit N` and path/rule scoping examples in help.
11. Fix the `orDefault(null)` class: never emit a replacement containing a literal `null` fallback or an unverified receiver in the safe tier; add a self-check that the suggested code analyzes before showing it.
12. Errors with a cause and a fix: "Path not found: /x (cwd /y). Pass a directory containing pubspec.yaml"; unknown command suggests nearest ("did you mean doctor?"); verify exit code 2 for both (do not print help to stdout on errors; use stderr).
13. `init --interactive` wizard: pick preset (recommended/strict/migration), choose excludes (tests, generated `*.g.dart`, `*.freezed.dart` by default), offer to write baseline and add `.gitignore` line; `init` prints what it wrote.
14. Make `.saropa_scan/` writes opt-out loudly and relocatable: `--output-dir`, default to user cache dir for `--read-only`; auto-append to `.gitignore` only with consent.
15. Add `--format github` (workflow annotations) and `--format suggestions` plus `--version`, shell completion, `-q/--quiet`, `--no-color`/`NO_COLOR`; document CI recipe (cache `.saropa_scan/cache`, `--changed-since`, SARIF upload) in a `docs/ci.md` and a ready-made Action.
