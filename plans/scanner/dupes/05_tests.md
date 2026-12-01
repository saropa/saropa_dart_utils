# 05 - Tests in migration and dedupe (saropa_scan)

Scope: what happens to a user project's tests when we (1) replace a local helper with a saropa_dart_utils call,
(2) find the tests themselves duplicated, (3) propose a new shared function, (4) hit Flutter/mocks/integration.
Contract reuse: `Finding` (ARCHITECTURE.md), `verify/` harness (before/after equivalence), `clones/` detector.
Library test conventions (observed in /test): mirror of `lib/` path (`test/string/x_utils_test.dart`), one `group('<member>')`
per public member, `test('should ...')` names, `flutter_test`, inputs inline (31 files use `for (final` tables already),
no mocks. These conventions drive the upstream-candidate generator and the util-side equivalence index.

## 1. Test-to-unit mapping (all later steps depend on it)
Run only over `test/**/*_test.dart` of the user project; never executes tests in scan mode.

| Signal | Rule | Weight |
|---|---|---|
| Call graph | test body calls symbol S (resolved if available, else name+import) where S is the finding's local helper | 0.5 |
| Import | test file imports the file defining S (or mirror path `lib/a/b.dart` <-> `test/a/b_test.dart`) | 0.2 |
| group()/test() title | title contains S name (camel/snake split, `should`/`returns` stripped) | 0.2 |
| Transitive | test calls caller C of S, C is a thin wrapper (1 call, no branching) | 0.1, marks `indirect` |

Mapping >= 0.6 = `direct`; 0.3-0.6 = `indirect` (never auto-deleted); <0.3 = unmapped (ignored). Per test, not per file:
a file mixing helpers is split by `group()`/`test()` unit.

## 2. Test delta: keep / delete / migrate (question a)
For each mapped test extract `cases[]` = (inputs, expected) literals via AST (args of the S call, `expect` matcher
value; non-literal args => case marked `opaque`). Compare to the util's equivalence class in the library tests.
Util side is indexed once by `catalog --refresh` into `assets/catalog/test_index.json`: per util id -> list of
(inputs, expected, groupTitle, file). Matching = normalized literal equality; expectations compared by value, not matcher.

| Test classification | Condition | Action | Auto? |
|---|---|---|---|
| `redundant` | every case matches a util case (same input->output) | delete test (and group if empty) | only with `--tests delete` and the fix verified (sec. 6) |
| `upstream-candidate` | >=1 case has input class the util lacks (empty, null, unicode, boundary, error) | keep until upstream PR merged; generate submission | never |
| `retarget` | test asserts project glue (wrapper's extra logic, defaults, mapping, side effects) | keep, rewrite call to the util; helper stays or becomes 1-line wrapper | yes if safe fix |
| `behaviour-diff` | same input, different expected (the util is NOT equivalent) | block the fix; downgrade finding to `review`; report the diff | n/a |
| `opaque` | non-literal inputs, mocks, time/random | keep, mark unverifiable | no |

Key rule: a `behaviour-diff` case is the most valuable output; it tells the user the replacement is unsafe even when
the catalog says "safe". It feeds back to `verify/` as a failing sample. Default for tests: **never delete silently**;
default `--tests report` (only the delta), `--tests retarget`, `--tests delete` are opt-in.

### Test delta JSON (`tests_delta.json`, one record per finding, also embedded as `finding.tests`)
```json
{ "schema":1, "findingHash":"...", "ruleId":"string.isNullOrEmpty", "localSymbol":"lib/u.dart#blank",
  "util":"package:saropa_dart_utils/string/string_extensions.dart#isNullOrEmpty",
  "tests":[{ "file":"test/u_test.dart","range":{"startLine":12,"startCol":3,"endLine":15,"endCol":5},
    "title":"blank returns true for ''", "mapping":{"score":0.8,"kind":"direct","signals":["call","import","title"]},
    "class":"redundant|upstream-candidate|retarget|behaviour-diff|opaque",
    "cases":[{"in":["''"],"out":"true","utilCovers":true,"utilTest":"test/string/x_test.dart:41"}],
    "action":{"op":"delete|retarget|keep|upstream","edits":[],"safety":"safe|review|unsafe"} }],
  "summary":{"redundant":3,"upstream":1,"retarget":2,"behaviourDiff":0,"opaque":1},
  "coverageDelta":{"before":null,"after":null,"note":"lcov optional, sec. 6"} }
```
Markdown/HTML report: table per helper (tests, class, action) plus "what you lose if you delete" list.

### Upstream candidate pack (`.saropa_scan/upstream/<util-id>/`)
- `<util>_test.dart` in library style: path mirrors lib, `group('<member>')`, `test('should ...')`, only the missing
  cases, titles derived from the user's test titles (rewritten to `should ...`), project names scrubbed
  (identifiers, strings flagged PII-ish by a simple heuristic -> replaced or case dropped; user must confirm).
- `ISSUE.md`: title "Add test coverage: <member> for <input class>", body = cases table, whether the util currently
  PASSES them (we run them via `verify/` harness against the pinned util version). Failing case => `PR_BUG.md` framing as
  bug report; passing => coverage-only PR. Prefilled `gh issue create` command shown, never executed.
- Licence/consent gate: nothing generated unless `upstream.enabled: true` in saropa_scan.yaml; a header comment lists
  provenance. Only user-authored test content, only after a consent prompt.

## 3. Duplicate tests (question b)
Tests are deliberately repetitive; a dedupe must preserve failure localisation. Own profile, `profile: tests`,
active only for `test/**`, `integration_test/**`; findings are `kind:"near-duplicate"`, `ruleId:"tests.table-driven"`,
severity `info`, excluded from default `scan` unless `--include-tests` (and from exit-code threshold).

| Situation | Dedupe helps? | Proposal |
|---|---|---|
| Same arrange/act/matcher shape, only literals differ, >= 4 tests, <= 3 varying slots | Yes | table: `for (final c in cases) test('... ${c.name}', ...)` or record list `(in, out, name)` |
| Same setup lines repeated at top of every test in one group | Yes | `setUp` (only if not mutated per-test; skip if setup values differ) |
| Same 3+ line assertion block (e.g. field-by-field expect) | Yes | helper `expectUser(actual, {id, name})` or custom matcher |
| Big literal fixtures repeated | Yes | shared fixture/golden-data table in `test/fixtures/` |
| Different matchers (throws vs equals), different act | No | keep |
| Bodies with branching, `await` ordering, mocks `verify` calls | No | keep, mark `unsuitable` |
| Each test has a distinct, descriptive title documenting a requirement | Harms readability | only offer if titles are template-able |
| Cluster spans >1 `group` or file with different subjects | No | keep |

Tests similarity profile (differs from production): ignore literal VALUES (`structHash` basis) but KEEP matcher
identity, the called symbol, and statement count; min 4 members (production default 3), min 3 statements-or-1 call+expect,
`--similarity 0.95` (production 0.85), identifiers of the unit under test NOT abstracted, test titles excluded from
the hash but used for naming the table cases. Generated table uses the first test's body as template; the proposal is
emitted as a suggestion edit (`fix.safety:"review"`, never `safe`) plus a before/after test-count line. Generated loop must give each case a unique
title (collision check) so failures name the row. Low priority: reported in a collapsed "Tests" section, last in order.

## 4. New shared function from duplicate production code (question c)
Inputs for the generated test file for `fnNew`: (1) call-site tests (mapped via sec. 1 to each occurrence) rewritten to
call `fnNew` - their cases become the table; (2) occurrence argument literals found in tests and in fixtures; (3) boundary
set by parameter type (`String`: '', ' ', unicode, null if nullable; `int`: 0, -1, max; `List`: [], single, dups);
(4) property tests only when a law is detectable from the anti-unifier: idempotent (`f(f(x))==f(x)`), no-throw,
round-trip with an inverse sibling in project, equals-original-occurrence (differential: new vs each old body kept as
`_legacy1..n` in the test file - strongest check; reuse `verify/harness.dart`). Properties are seeded random (fixed seed,
default 200 draws), no extra dependency.
Safety loop (`saropa_scan dupes --apply --verify-tests`): after the rewrite, run the mapped tests only (`dart test <files>` /
`flutter test <files>`), then the full affected package if `--full`. Pass = proceed; fail = auto-revert via the WS-C undo
journal and mark finding `blocked:tests-failed` with the failing test titles. Coverage preservation (needs lcov, optional):
run mapped tests with `--coverage` before and after; require covered-line count of the touched region not to drop except for
lines moved into the new fn that its new tests cover (`covered(fnNew)` >= `covered(old bodies)` by case); report in
`coverageDelta`. Without lcov: fall back to a case-count check (cases before <= cases after).

## 5. Flutter, mocks, integration (question d)
- Widget tests: map via `find.byType(X)` / `pumpWidget(X(...))` instead of call graph; a helper extracted from build code
  is `indirect` only. Never merge `testWidgets` bodies that differ in `pumpWidget` args unless pure data. Pure util
  replacement inside a widget rarely changes pixels; still re-run the widget tests, mark `needs-run`.
- Golden tests (`matchesGoldenFile`): never edit, delete or parameterise; goldens are the output not the input. If the
  fix could change rendering (text, colour, format), flag `golden-risk` and require running them; a table is OK only when each
  row has its own golden file name (`goldens/${c.name}.png`) - report as `review`.
- Mocks (`*.mocks.dart`, `@GenerateMocks`, mockito/mocktail): generated files are excluded from scanning and from
  mapping; tests whose `when(...)` stubs a local helper are `opaque` (changing the helper breaks the stub). Fakes/mocks of a
  helper = retarget impossible -> report only. If a mock class implements a class we propose to extract, warn.
- Integration tests (`integration_test/`, `flutter drive`): tracked only as `indirect`; never altered; verification step
  lists them as "not run (device needed)". Test helpers under `test/**` (non `_test.dart`) are scanned as test-support
  with the tests profile.

## 6. Where the util lives (question e)
| Condition | Placement | Tests follow |
|---|---|---|
| Generic, pure, no project types, equivalent to an existing util | do not extract; use saropa_dart_utils | tests per sec. 2 |
| Generic, pure, no equivalent, >= 3 occurrences across >= 2 files | propose upstream (and local stopgap) | local `lib/utils/<x>.dart` + `test/utils/<x>_test.dart` now; upstream pack when accepted, then delete local copy and local tests (redundant by sec. 2) |
| Uses project types, config, or I/O | local `lib/utils/` or nearest shared package | tests move to mirror path `test/utils/` |
| Used in only one feature folder | stay in that feature | tests next to it |
Decision score exposed as `placement:{"where":"upstream|local|feature","reasons":[..]}`; user can override in yaml
(`placement.default: local`). Moved tests keep git history by `git mv` suggestion in the report (we do not run git).

## 7. CLI / VS Code surface
```
saropa_scan tests   [path] [--rule id] [--format json|md|html] [--tests report|retarget|delete] [--out dir]
saropa_scan fix     --tests report|retarget|delete  --verify-tests [--full] [--coverage]
saropa_scan dupes   --include-tests [--profile tests]
saropa_scan upstream <util-id|finding-hash> [--out .saropa_scan/upstream]   (generates pack, never posts)
```
Exit codes unchanged; `behaviour-diff` => exit 1 for that finding. VS Code: code lens above a replaceable helper
("3 tests: 2 redundant, 1 upstream"), tree view node "Test delta", quick fixes "Retarget tests", "Delete redundant tests (preview diff)",
"Generate upstream test pack", "Convert to table-driven"; status bar shows verify result; CodeLens opens a side-by-side diff
of test vs util case coverage. Config keys: `tests.include`, `tests.profile`, `upstream.enabled`, `placement.default`.

## 8. Risks
| Risk | Mitigation |
|---|---|
| Deleting a test that guards project behaviour (false redundancy) | literal-only equality; opaque cases never redundant; opt-in delete; diff preview; undo journal |
| Util test index is stale vs pinned version | index stores util version; mismatch => `unknown` class, no delete |
| Table-driven refactor hides failures | unique per-row titles, min 4 members, review-only |
| Leaking private data in upstream pack | opt-in, scrub heuristic, manual confirm, no network |
| Mapping wrong (name collisions) | per-test score, `direct` only for destructive actions |
| Running tests slow/hangs | timeout, only mapped files, `--no-run` default for `scan` |

## 9. Test plan (for saropa_scan itself, tool/scanner/test/, fixtures in test/fixtures/tests_*)
- Mapping: fixtures with call/import/title/transitive signals, name collision, mirror path; assert score and kind.
- Case extraction: literals, opaque args, records, `expect(..., throwsA)`; matcher normalisation.
- Classification: golden JSON for one fixture project of each class (redundant, upstream, retarget, behaviour-diff, opaque).
- Upstream pack: generated file analyzes cleanly, passes against current util, follows library style (regex check on titles/groups),
  scrub removes planted PII.
- Tests profile: cluster of 5 data-only variants -> one finding; 3 variants, differing matchers, mock-verify bodies -> none; round-trip: applied table
  produces same test count and all pass.
- Sec. 4: differential test generation for two copies of a function; failing mapped test => fix reverted and finding blocked.
- Flutter fixtures: golden/mocks/integration skipped or flagged as specified; generated `*.mocks.dart` never reported.
- CLI/exit codes, JSON schema validation, extension unit tests for code lens/tree with canned `tests_delta.json`.
