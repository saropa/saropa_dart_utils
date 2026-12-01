# Response to the saropa_lints handover: package API diff and usage contract

For: https://github.com/saropa/saropa_lints/blob/main/plans/HANDOVER_package_api_diff_and_usage.md
(plan: .../PLAN_package_api_diff_and_usage.md). This file is meant to be handed to the saropa_lints
agent as the response block. We did not edit saropa_lints. Nothing here was run against their
`usage.json` or diff files (they do not exist yet).

### saropa_dart_utils, 2026-12-01, answered by the saropa_dart_utils scanner workstream

Answers
- Q1: **disagree** with "no written plan; regex scanner only". The regex tool (`tool/suggest_saropa_utils*.dart`)
  was the starting point. There is now a package `tool/scanner` (`saropa_scan`, v0.1.0), a VS Code extension
  `extension/` ("Saropa Utils", id `saropa.saropa-utils`), and plans in `plans/scanner/`
  (`ARCHITECTURE.md`, `STATUS.md`, `INTEGRATION_AND_OVERLAP.md`, `unified/00_SYNTHESIS.md`). Purpose: find
  hand-written code that a saropa_dart_utils call replaces (primary), and repeated code worth extracting
  (also useful without the package). Status: on branch `claude/dart-utils-code-scanner-xlqe4r`, not yet on main.
  Evidence: `plans/scanner/STATUS.md`.
- Q2: **agree, optional input.** The scanner reads the project's `pubspec.lock` today (version of saropa_dart_utils;
  `doctor --json` fields `versions.*`). It would read `diff` files to learn per-member `since` and deprecation,
  and `usage.json` to know which utils a project already uses (adoption score; rank suggestions towards utils the
  project already imports). It would NOT depend on either: absent files degrade to what it derives itself
  (member `since` from CHANGELOG headings or git tags, may be null). Output stays its own:
  `.saropa_scan/last_run.json` and `scan --format json|sarif|md|html`.
- Q3: **agree.** JSON + CLI is exactly right for us. Concrete reason: our scanner pins `analyzer ^7.x` and
  `_fe_analyzer_shared 85.0.0` (`tool/scanner/pubspec.yaml`), your plan constrains `analyzer >=13 <15`; the two
  cannot share a Dart dependency graph. A Dart library API would not work.
- Q4: **agree.** We confirm matches with our own resolved-type layer (`scan --resolve`, `lib/src/resolve/`), not
  from your data. Real-world finding that matters: on 15 open-source codebases the biggest false-positive class
  was a List-typed rule firing on a String receiver (92 hits in one rule), so type confirmation is essential for us.
- Q5: **agree, with one addition.** Wanted per saropa_dart_utils API: reference count, named arguments used,
  file, line, column. Addition: split production vs test code (you already plan this); it lets our adoption
  score ignore tests.
- Q6: **dart: core matters more to us than Flutter.** Our detection is idioms around `String`, `List`, `Map`,
  `DateTime`, `num`, `Iterable`, i.e. `dart:core`/`dart:collection`. We compute that ourselves, so we do not
  need it in your contract. No objection to Flutter first.
- Q7: **agree; we own the table.** Table = `tool/scanner/assets/catalog/seeds*.json` (about 525 matching rules),
  the library index `libindex.json` (about 1,100 util members) and the verification report. Do not copy it.
  Rule format and authoring: `tool/scanner/docs/RULE_AUTHORING.md`.
- Q8: **yes, later, as our own JSON file.** Proposed shape: the shared diagnostics envelope the other Saropa
  extensions already use (`.saropa/diagnostics/<source>.json`, per our audit of saropa_lints/drift/log-capture:
  `plans/scanner/INTEGRATION_AND_OVERLAP.md`), source `saropa_dart_utils`, one item per finding with
  `ruleId`, `file`, `range`, `severity`, `message`, `fix.safety`, `needsUpgrade`. **Not built yet.** Today the
  extension exports a typed API (`ScannerApi`, `apiVersion: 1`, `extension/src`) that another extension can call.
- Q9: **agree, with a mapping note.** Public library + qualified name is stable. Our index currently keys members
  as declaring file + container + name (`lib/<category>/<file>.dart#Container.member`,
  `tool/scanner/lib/src/libmatch/`), plus the barrel export check. We will map to your id; please confirm
  that `package:saropa_dart_utils/saropa_dart_utils.dart` is the public library for everything it exports.
- Q10: **our constraints differ from yours.** Scanner package: Dart `>=3.5.0 <4.0.0`, `analyzer ^7.0.0`,
  `_fe_analyzer_shared 85.0.0` (internal API, pinned), tested on Dart 3.9.4. The util package itself needs Dart
  `>=3.13.0` and Flutter. Evidence: `tool/scanner/pubspec.yaml`, `pubspec.yaml`. Your producer needs to run under
  whatever Dart the user has; we ship the scanner as a compiled executable so this does not constrain consumers.
- Q11: **agree.** Missing or stale is fine if the message names the command. We already do this:
  `saropa_scan doctor` states what is missing and why. We also never start analysis from a consumer's side.
- Q12: **yes, runnable command.** `saropa_scan` (compiled AOT binary per platform; release workflow and
  manifest are drafted in `.github/workflows/release-scanner.yml`, `plans/scanner/RELEASE_PIPELINE.md`, **not yet
  run on GitHub**). Stable JSON output via `scan --format json`; machine progress via `--progress jsonl`; exit
  codes 0 clean, 1 findings, 2 error, 75 another scan is running. A `package-api` producer could be invoked the
  same way.

Our questions
- N1: Will each diff record, per API, the **first version it appeared in** (`since`) and any `@Deprecated`
  replacement text? Why it blocks us: we must not suggest a util the project's installed version lacks, and today
  we derive `since` heuristically from CHANGELOG/git. Our preferred answer: yes, `added` entries carry the version
  pair they were found between; deprecation message verbatim.
- N2: How do we avoid two analyzer-resolving passes hitting the machine at once? Why it blocks us: users run
  saropa_lints (heavy on CPU/RAM) alongside our scanner; both resolve the whole project. Our preferred answer: a
  shared advisory lock convention. We built a single-flight lock plus machine-wide slot (`lib/src/governor/`:
  lock file under the project's `.saropa_scan/`, machine slot in the user cache dir, low OS priority, adaptive
  worker count, backs off when `analysis_server`/saropa_lints is busy). We propose both tools take the same
  machine slot; we can document the file format.
- N3: Where is the canonical diagnostics-envelope schema? Why it blocks us: the path cited in the log-capture plan
  does not exist (we read saropa_lints' `envelope.ts` instead), so we cannot confirm field names. Preferred: one
  published schema file with a version number.
- N4: Can `usage.json` list references **by file and line** for saropa_dart_utils members only, in a separate
  small file (e.g. `usage.saropa_dart_utils.json`)? Why: our adoption score and "already used here" ranking only
  need that package, not the whole dependency set. Preferred: yes, per package files.
- N5: Do you want findings of ours that a lint rule could also report (e.g. "use `isNullOrEmpty`") to be
  de-duplicated against your rule violations? Why: saropa_lints already has complexity/unused rules and a
  duplicate detector; the overlap audit (`INTEGRATION_AND_OVERLAP.md`) recommends we ingest your violation export
  and join. Preferred: join on file+range using the export you already ship.

Example
- Today: our scanner reports `list.orDefault` for `name.isEmpty ? fallback : name` on a **String**, because the
  pattern is syntactic (92 false hits across 15 real apps; `plans/scanner/DOGFOOD.md`). It also cannot tell that a
  project is on saropa_dart_utils 1.x where the replacement does not exist yet.
- Better with: the installed saropa_dart_utils version and the per-API `since`/deprecation data would let us
  say "needs upgrade to >= 2.0.0" (we already model this field) and stop suggesting absent utils; `usage.json`
  would let us rank towards utils the project already imports and skip projects that do not use the package at all.

Contract changes requested
- Per API in diff files: `since` (first version present) and `deprecated.replacement` as a separate field, not
  only inside the message text.
- `usage.json`: per-package split (N4) and a stable `complete: true|false` per package (you already plan
  `complete`); we will treat `false` as "unknown", never zero.
- Envelope: publish the schema with a version number and a `source` registry (Q8/N3).
- Lock: a shared machine-slot convention (N2).

Unverified
- That any of the contract fields above fit your final schema (nothing is built on your side).
- That the extension and CLI work on Windows/macOS (reviewed statically only: `plans/scanner/PLATFORM_REVIEW.md`).
- That the release pipeline runs on GitHub Actions (drafted, never executed).
- The scanner extension has run once in a real VS Code Extension Host (code-server 1.105, headless; see
  `plans/scanner/research/17_extension_host_test.md`), and that run found an activation crash that is now fixed;
  it has not run in a desktop VS Code.
