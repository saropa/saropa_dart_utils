# Changelog

All notable changes to `saropa_scan` are documented here.
Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versioning: [SemVer](https://semver.org/).

## [Unreleased]

Purpose, restated: find where code could use `saropa_dart_utils` (primary), and find repeated code worth extracting (useful without the package too).

### Changed

- The per-project state directory moved from `<root>/.saropa_scan/` to `<root>/.saropa/scan/`; `<root>/.saropa/` is shared with other tools, so only the `scan` child is ever read, written or removed. Every path derives from one constant (`stateDirName` in `lib/src/state_dir.dart`). An existing `.saropa_scan` is migrated once per root on first access (rename; recursive copy+delete only if the rename fails): symlinked legacy dirs, symlinked entries and a symlinked `.saropa` are refused, and when both locations exist only missing entries move while conflicts stay in the old directory. The default excludes (`saropa_scan.yaml`, clone detection) cover both paths; the user-home `~/.saropa_scan/share_pepper` is unchanged. The VS Code extension runs the same migration before reading or writing the directory. Add `.saropa/scan/` to `.gitignore` (the old `.saropa_scan/` line can stay until every checkout has migrated).

### Fixed

- `string.isContainsAnyInList` (both forms) no longer fires on `list.any((e) => set.contains(e))` when the receiver is declared in the same file as a `Set`/`List` (typed declaration or collection literal): that is exact membership, and the String-extension rewrite did not compile. A name also declared as `String` in the file keeps the finding. New catalog guard `receiverNotDeclaredCollection` (`lib/src/match/receiver_decl.dart`); the embedded catalog was regenerated. BUG-047.
- `receiverNotDeclaredCollection` hardened: a same-name `String`/`dynamic`/`var`/`final` (non-literal) declaration or untyped closure parameter cancels the veto, literal initialisers need a declaration keyword (`obj.name = {...}` no longer counts), and nested/record/function-type generics (`Set<(String, int)>`, `Set<Foo<Bar, Baz>>`) are recognised; `obj.x` receivers are still reported.
- `receiverNotDeclaredCollection` no longer treats declaration-shaped text inside comments (`//`, `/* */`, `///`) or string literals (raw, triple-quoted, multi-line) as a declaration; the file is lexed once (cached per source) and comments/strings are blanked before the check, so a real String-receiver finding is not hidden.
- `blankCommentsAndStrings` no longer returns the source unchanged when the lexer fails; a regex fallback (`blankCommentsAndStringsFallback`) strips comments and plain/raw/triple-quoted strings so decoys still cannot hide a finding.
- Findings can now be suppressed with the standard `// ignore: <ruleId> -- reason` (same or previous line) and `// ignore_for_file: <ruleId>` comments, matching the editor quick-fix; `// saropa_scan:ignore` still works (BUG-048).
- Rule text for `datetime.addDays` / `subtractDays` no longer claims calendar days (the utils move fixed 24-hour days), and stale `isDateAfterToday`, `isYesterday` and `groupByTransform` text is corrected.
- `scan`, `dupes` and `fix` failed on Windows with `SignalException: Failed to listen for SIGTERM` (errno 50). SIGTERM is no longer watched on Windows, and signal registration errors are ignored on every host.
- Stopping `watch` waited for the running rescan, and SIGTERM exited 130. A stop signal now cancels the rescan in flight, partial findings are not cached, and the exit code is 143 for SIGTERM and 130 for SIGINT.
- Six rules in `seeds.json` named extensions that do not exist (`list.orEmpty`, `map.orEmpty`, `iterable.takeLast`, `iterable.dropLast`, `iterable.countWhere`, `iterable.containsAll`); they now name `ListDefaultEmptyExtension`, `MapDefaultEmptyExtension`, `IterableTakeDropLast` and `GeneralIterableExtensions`. A new test checks that every seed `util` is declared in its import (part files included).
- Rules rated `safe` whose rewrite can fail to compile or change behavior are now `review`: `iterable.countWhere` (the util needs non-nullable elements, which a token match cannot see), `string.splitIntoLines` (`''` gives an unmodifiable list), the `isSameDay(DateTime.now() ± 1 day)` forms of `datetime.isYesterday` / `isTomorrow` (calendar step versus 24 hours across DST), and `url.removeQuery` / `url.stripFragment` (the utils now drop the bare `?` and `#` the manual forms keep).
- `string.isEquals` no longer fires when either operand uses `?.` (the rewrite returned `bool?`), and `map.ensureKey` no longer fires, message included, when the value contains `await` (the `ifAbsent` callback is synchronous). New guard `holeHasNoAwait` in `lib/src/match/guards.dart`.
- Rule reasons and notes updated for library fixes: `string.capitalize`, `titleCase` and `lowerCaseFirstChar` take the whole first character (the only remaining difference from the manual forms is a cased letter outside the Basic Multilingual Plane); `getEverythingBefore` / `After` / `AfterLast` cut at UTF-16 offsets like the manual forms; `endsWithAny` compares whole suffixes and skips empty entries; `isValidIpv4` rejects signs, spaces and hex; `firstDayNextMonth` uses calendar fields. Stale `generated.json` messages for `endsWithAny`, `getEverythingAfter`, `getEverythingAfterLast`, `removeQuery` and `stripFragment` were corrected, and the README sample output matches the new `string.capitalize` reason.

### Added

- One-line stderr notice `Moved scanner state: .saropa_scan -> .saropa/scan` the first time a legacy state directory is migrated (wording in `migrationNoticeText`, `lib/src/state_migration.dart`). Silent when nothing moved, on later runs, with `--no-log`, and with `--progress jsonl`; stdout and `--format json` are unaffected.
- Migration sweeps stale `<dest>.migrating-*` temp directories (older than 1 hour) left by a crashed copy fallback; real directories only, links never followed or deleted.
- Every finding states why: catalog entries gain a required `why` (written once per rule id, inherited by all of that id's entries across files and overlays at load time). Messages read ``<headline> Why: <why> Replace with `...`.`` in VS Code Problems, CLI text, markdown and SARIF; Finding JSON gains `why`; SARIF rules gain `fullDescription` and `help`; `explain` prints it. Library-copy findings carry a reason per match tier, and `libmatch --derive-catalog` candidates carry a `why`. `catalog --refresh` and verification keep existing reasons; libmatch corroboration ignores the reason text. `test/catalog/shipped_why_test.dart` fails on a matchable id without a reason or with two different ones.
- Library match in `scan`, on by default (`--no-lib-match`, config `libMatch: false`): code that copies a util member is reported with the catalog findings, de-duplicated; agreeing findings corroborate each other. The prebuilt `assets/catalog/libindex.json` (1102 members, embedded in the executable) is used, else an index is built from the installed package. Reports lead with "N opportunities to use saropa_dart_utils in M files"; JSON summary gains `utilsOpportunities`, `utilsOpportunityFiles`, `byUtil`, `needsUpgrade`, `repeatedCodeClusters`.
- `libmatch` command (`--preset strict|balanced|loose`, `--include-unproven`, `--[no-]diverges`, `--[no-]literals`, `--candidates kgram|ulf|both`, `--explain`, `--build-index`, `--derive-catalog`, `--flutter`).
- `scan --repeated` (alias `--dupes`, config `scan.repeatedCode`) adds repeated-code clusters as a second report section; `dupes` stays a full command.
- `dupes` defaults and flags: a block needs 2 occurrences when substantial (>= 8 statements or >= 60 tokens), 3 when small (config `dupes:`, `--min-occurrences-large/-small`, `--large-block-statements/-tokens`). New flags `--preset`, `--similarity`, `--min-tokens`, `--max-gap`, `--ignore-literals`, `--ignore-identifiers`, `--ignore-types`, `--call-order-insensitive`, `--cross-file-only`, `--include-tests`, `--no-boilerplate-filter`, `--sweep`, `--explain-pair`, `--show-nested`, `--engine` (only `classic`). Findings carry `stableId`; nested blocks are in `related`.
- `dupes` noise filters: generated code (file name and header comment), test/example/fixture/translation paths, data tables and declaration-only shapes, tiny expression clusters, boilerplate-sized mega clusters, single-file idioms. Measured precision on a hand-labelled sample moved from about 10 percent to about 52 percent (strict reading).
- Automatic receiver-type check for type-ambiguous rules (`needsResolve` in the catalog, optional `resolvedConfidence`): confirmed raises confidence, a provable mismatch drops the finding, unresolved keeps the low confidence and demotes `safe` fixes to `review`. `--no-resolve` opts out; `--resolve` checks every typed rule. SDK discovery (`DART_SDK`, `dart` on PATH incl. Flutter's shim, `FLUTTER_ROOT`, `flutter` on PATH, SDK beside the executable) and a syntactic fallback when none is found.
- Strict verification is configurable: `strictVerification` (default true) and `--lenient-verification`; the footer counts safe rules downgraded as unverified.
- Version awareness: the project's `saropa_dart_utils` version is read from `pubspec.lock` (hosted, git, path, workspace, melos); the catalog and library index record the util version they target (2.0.0) and a per-member `since`; findings that need a newer util carry `needsUpgrade: '>=x'` (`fix.requiresUpgrade`). `doctor` gains `versions` and `libindex` checks and `--json` fields `projectUtilVersion`, `catalogUtilVersion`, `libindexUtilVersion`, `compatible`.
- Resource governor: single-flight project lock (`--lock wait|fail|attach|off`, `--lock-timeout`), one scan per machine by default (`--max-concurrent-scans`), low process priority (`--priority`, `--no-priority-change`), `--jobs auto` (adapts to load; default), `--max-cpu`, `--max-memory`, `--min-free-memory`, `--defer-if-busy`, polite mode next to an analysis server or saropa_lints, exit code 75, `lock` and `throttle` progress events, a `governance` check in `doctor`. Environment: `SAROPA_SCAN_LOCK`, `SAROPA_SCAN_MAX_CONCURRENT`, `SAROPA_SCAN_PRIORITY`, `SAROPA_SCAN_CACHE_DIR`.
- `--max-file-bytes` (default 4 MiB; larger files are skipped and reported).
- New commands: `libmatch`, `tests` (classify tests against proposed replacements, report only), `upstream` (opt-in, scrubbed test pack), `ulf` (prototype). The top-level `--help` now lists every command in groups.
- 20 new catalog rules from the real-code runs (`seeds_dogfood.json`: `iterable.groupBy`, `iterable.groupByTransform`, `object.mapNonNull`, `string.capitalize` variants, `list.takeSafe`, `double.isCloseTo` with named tolerances); the catalog now has 543 matchable rules across 256 ids and 981 reference entries.
- Test tags and presets: `dart test` runs the fast suite; `dart test -P all -j 1` runs everything (`slow`, `exec`, `git`, `network`, `memory` tags); `-P ci`. See `test/README.md`.
- Docs: `docs/` guides, demo README and `plans/scanner/STATUS.md` rewritten against the compiled executable.

### Changed

- Catalog false-positive fixes found by dogfooding on 15 real codebases: String-versus-List rules (`list.orDefault`, `list.nullIfEmpty`, `list.isListNullOrEmpty`, `list.isNotListNullOrEmpty`, `string.nullIfEmpty`) moved below the display threshold until the type is resolved; `noNullAwareInReceiver` added to `orEmpty`-style and numeric-default rules; `num.clampNonNegative`, `maxOfMany/minOfMany`, `json.toIntJson`, `num.average`, `int.modulo` lowered; behaviour-changing equivalents carry notes. Hand-labelled precision at confidence 0.5 or more: 70 to 95 percent on 40-finding samples (plus or minus 7 points; labelled by the same party that made the fixes).
- `libmatch` and `scan` default findings are `safe` only when an inlining round trip reproduces the original code.
- Every read and write under `.saropa_scan/` goes through one gateway that refuses symlinks and escapes; cache entries carry an HMAC keyed by a per-user secret outside the repository.
- The extension is named "Saropa Utils" (`saropa.saropa-utils`).

### Fixed

- Two analyzer type errors in the scanner source: local-rename declaration tokens in `assure/inline.dart` are now typed `Token` (were `dynamic`), and the repeated-code cluster id in `report/report.dart` is cast to `Object?` before joining the `Set<Object>`. Behavior unchanged.
- `dupes` no longer crashes on error-recovered syntax trees (it failed with a `RangeError` on two of 15 real codebases).
- `helpers` now finds the demo's redundant helpers (3 found).
- Provenance trailers record a real catalog hash (previously the hash of empty input); `verify-provenance` reported `ok` on a 9-commit demo run (the earlier same-run drift report was not reproduced, but only that one scenario was re-run).
- The strict-verification opt-out is reachable from the config file and the command line.

## [0.1.0] - 2026-12-01

First version. `saropa_scan` finds code in a Dart or Flutter project that re-implements `saropa_dart_utils`, rewrites it with undo, and reports repeated code. It is pre-release software: the parts listed under "Experimental" have been built and tested but not used on real projects at scale.

### Added

- Command line tool `saropa_scan` (run from source with `dart run`, or compiled to one executable that carries its own copy of the rule catalog). Exit codes: 0 clean, 1 findings at or above `--fail-on`, 2 error, 130 / 143 interrupted.
- `scan`: reports replaceable code as text, JSON, JSONL, SARIF, Markdown or HTML. Findings below 0.5 confidence are hidden by default and counted (`--all` shows them, `--min-confidence` sets your own threshold). Options for baselines (`--baseline`, `--write-baseline`), `--changed-since`, `--files` / `--files-from`, `--fail-on`, `--config` and `--low-priority skip|low|normal`.
- A rule catalog of 525 matchable patterns across 252 rule ids (strings, dates, numbers, lists, maps, iterables and more), plus about 990 generated reference entries describing the library's public members. Matching ignores spacing, comments and local names; rules can carry guards (`noNullAwareInReceiver`, `receiverIsPlainIdentifier`, `holeIsSideEffectFree`, `sameTextHoles`). Matching is syntactic.
- Safety tiers `safe`, `review` and `unsafe`, and a strict verification policy: the catalog loader keeps a rule `safe` only when `verification.json` (produced by `catalog --verify --allow-exec`) proves it equivalent to the original; unverified rules are applied as `review` with the reason in their notes.
- `fix`: applies rewrites with `--safety safe|review`, `--dry-run`, `--rule`, `--limit`; adds imports; journals every run so `fix --undo [--run-id]` restores the files; refuses symlinked or out-of-tree targets. Each fixed site gets a short comment by default (`--comment off|brief|full`, removable with `comments strip`).
- Provenance and git: optional commits per rule, cluster or run on a new branch, with `Saropa-Scan-*` trailers, notes and signing options; a manifest of file hashes per run; `verify-provenance` and `revert`.
- `dupes`: finds repeated code (clone detection) with `--min-statements`, `--min-occurrences` and `--similarity`, suggests a helper signature, and explains clusters with `explain-cluster`.
- `scan --resolve`: asks the Dart analyzer for receiver types to drop false matches (needs `dart pub get` in the target).
- Diagnostics: `explain`, `why-not`, `doctor` (including `--why-skipped`).
- Project health and workflow commands: `stats` (adoption score, trend, badge), `heatmap`, `helpers`, `search`, `pr-description`, `share export|rank` (anonymous hash-only summaries; nothing is uploaded), `ci init|check`, `hooks install|uninstall`, `watch`, `verify-equivalence`.
- Configuration file `saropa_scan.yaml` (`include`, `exclude`, `severities`, `ignore`, `minConfidence`, `failOn`, `lowPriority*`, `catalog`, `provenance`), `init` and `exclude list|add|remove`; suppression comments `// saropa_scan:ignore` and `// saropa_scan:ignore-file`.
- Large projects: per-file cache, parallel isolates (`--jobs`), `.gitignore` support, `--exclude` / `--exclude-from`, and `--progress jsonl` events on stderr.
- Low-priority handling for tests, examples and tooling (`skip`, `low`, `normal`).
- Catalog tooling: `catalog --list`, `--refresh`, `--embed`, `--verify`; `SAROPA_SCAN_CATALOG` and `--catalog-dir` to use another catalog.
- Demo project (`demo/`), clone-detector benchmark (`bench/`), corpus runner over pinned pub.dev packages (`corpus/`), and CI workflows for the package (analyze, test, executables for Linux, macOS and Windows) and the VS Code extension.

### Security

- Nothing is executed unless you pass `--allow-exec` (`catalog --verify`, `verify-equivalence`). Executed harnesses run in a child process with a scrubbed environment, output limits and a timeout, but without network or filesystem isolation.
- The scanned project's package configuration is not read for verification unless `--trust-repo-package-config` is given.
- Config files are size-limited, YAML anchors are rejected, and globs are matched in linear time.

### Experimental and known limitations

Superseded by the current list in the README ("Known limitations") and in `plans/scanner/STATUS.md`. Items originally listed here that are now resolved: the strict-verification opt-out, the top-level help listing, `helpers` on the demo, the provenance catalog hash.
