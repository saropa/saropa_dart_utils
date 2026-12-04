# avoid_stack_trace_in_production false positives in JsonUtils

The saropa_lints rule `avoid_stack_trace_in_production` reports four `dart:developer` `log()` calls in `lib/json/json_utils.dart` as exposing stack traces to user-visible output, although `log()` writes to developer tooling. The rule's exemption for `dart:developer` `log()` depends on resolved types, so it is skipped in an unresolved scan.

## Finish Report (2026-12-03)

### Change

Commit `bebce98c` adds 12 comment lines to `lib/json/json_utils.dart` and removes none. Each of the four `log()` calls, in the `FormatException` handlers, receives a two-line explanation of why the stack trace is kept, followed by `// ignore: saropa_lints/avoid_stack_trace_in_production -- false positive: dart:developer log() is not user-visible`. No executable code changes. The matching `CHANGELOG.md` entry is committed in `82af965`.

### Review

A low-effort code review of `bebce98c` returned no findings.

### Test audit

A search of `test/` for `json_utils` and `JsonUtils` matched three files:

| File | Relevance |
|------|-----------|
| `test/json/json_utils_test.dart` | Imports `lib/json/json_utils.dart` |
| `test/json/json_decode_helpers_test.dart` | Imports `lib/json/json_utils.dart` |
| `test/parsing/canonicalize_json_utils_test.dart` | Name match only; imports `canonicalize_json_utils.dart`, so it was not run |

The change is comment-only and breaks no assertion.

### Test results

Command:

```
flutter test --no-pub test/json/json_utils_test.dart test/json/json_decode_helpers_test.dart
```

Result: 38 passed, 0 failed, exit code 0.

### Verification

Free physical RAM before each analyzer or scan run was above the 4 GB floor (7.27 GB, 7.30 GB, 7.59 GB).

| Check | Result |
|-------|--------|
| `dart run saropa_lints scan . --files lib/json/json_utils.dart --format json` | Exit 0, 803 rules loaded, 0 diagnostics |
| Control scan: copy of the file under `d:\tmp\ctrl_astp` with the four ignore lines removed, using copies of the project's analysis options and pubspec | Exit 1, 4 diagnostics, all `avoid_stack_trace_in_production` (lines 41, 101, 183, 208 of the copy) |
| `dart analyze lib/json/json_utils.dart` | `lib/json/json_utils.dart`: 0 errors, 0 warnings |

The control scan shows that the rule runs under the project configuration and fires at all four sites without the ignore comments. With the comments in place, none of the four is reported. The scans used saropa_lints without `--resolve`; a resolved scan and the editor diagnostics are unverified.

### Upstream bug report

`D:\src\saropa_lints\bugs\avoid_stack_trace_in_production_false_positive_unresolved_developer_log.md` (status: Open).

## Hardening and stale-ignore check (2026-12-03)

### Resolved scan

Scans of a copy under `d:\tmp\astp_resolve` (all of `lib/`, the project analysis options and package config), covering `json_utils.dart`, a second copy of it with the ignore lines removed, `base64_utils.dart` and `async_more_utils.dart`:

| Mode | `avoid_stack_trace_in_production` findings |
|------|--------------------------------------------|
| Without `--resolve` | 8: four in the copy without ignores, two in `base64_utils.dart` (lines 59, 104), two in `async_more_utils.dart` (lines 28, 56) |
| With `--resolve` | 0 |

The ignores are not needed under resolution. They are needed for the scan without `--resolve`.

### Further ignores

The four calls in `base64_utils.dart` and `async_more_utils.dart` were reported without `--resolve`, so each received the same ignore. The rationale and removal condition are stated once, near the `dart:developer` import in `json_utils.dart`; the other two files point to it, and the repeated rationale comments in `json_utils.dart` were removed. The changes are comment-only.

### Upstream repro

The snippet in the upstream bug report, run with `--tier comprehensive`, is reported without `--resolve` and not reported with it. The `developer.log` prefixed form behaves the same way. A control file with a locally declared `log()` is reported in both modes. The report was amended with these results.

### Stale-ignore check

`scripts/check_stale_ignores.py` (logic in `scripts/modules/stale_ignores.py`) copies the Dart files under `lib/`, `test/` and `bin/` to a system temporary directory, removes `saropa_lints/` ids from `ignore` and `ignore_for_file` comments, enables exactly the named rules, and scans once without and once with `--resolve`. An entry is stale only when neither scan reports its rule where the comment applies; a finding of that rule elsewhere in the file that no comment accounts for makes it uncertain. A failed, partial or under-configured scan exits 2 with no staleness verdict. Ids without the `saropa_lints/` prefix are not examined. The step in `.github/workflows/release_gate.yml` is non-blocking; the `ci` workflow is disabled on GitHub.

saropa_lints also ships `scan --find-stale-ignores`, which runs resolved only.

### Run result

129 entries checked: 45 live, 84 stale, 0 uncertain, 0 outside the scanned folders. `git status` and `git diff` were identical before and after the run. The stale entries were reported only; none was removed.

| Rule | Stale entries |
|------|---------------|
| `avoid_datetime_constructor` | 41 |
| `avoid_datetime_constructor_unvalidated` | 15 |
| `prefer_asmap_over_indexed_iteration` | 11 |
| `avoid_passing_self_as_argument` | 3 |
| `prefer_spread_over_addall`, `prefer_await_over_then`, `avoid_money_arithmetic_on_double` | 2 each |
| `require_catch_logging`, `prefer_wildcard_for_unused_param`, `prefer_correct_callback_field_name`, `is_future`, `avoid_unnecessary_nullable_fields`, `avoid_public_late_final_without_initializer`, `avoid_ignoring_return_values`, `avoid_future_ignore` | 1 each |

Cross-check with `dart run saropa_lints scan . --find-stale-ignores` (803 project rules, resolved only): 90 stale entries, 80 in common. The 10 it adds are the eight `avoid_stack_trace_in_production` ignores and two `no_equal_arguments` ignores, which the two-mode check counts as live. The 4 it omits name `avoid_passing_self_as_argument` (3, all in a test file) and `avoid_unnecessary_nullable_fields` (1), which the project configuration does not list.

### Tests and checks

| Check | Result |
|-------|--------|
| `python -m unittest scripts.tests.test_stale_ignores` | 16 passed |
| `flutter test --no-pub` on `json_utils_test.dart`, `json_decode_helpers_test.dart`, `base64_utils_test.dart`, `async_more_utils_test.dart` | 62 passed, 0 failed |
| `dart analyze` on the three changed library files | No issues |
| `dart format --set-exit-if-changed` on the same files | 0 changed |
| `dart run saropa_lints scan` without `--resolve` on the same files, ignores in place | Exit 0, 803 rules loaded, 0 diagnostics |

The CI step has not run on GitHub. Editor diagnostics are unverified.

## Stale-ignore check review fixes (2026-12-03)

| Finding | Outcome |
|---------|---------|
| An id naming no current rule made the loaded rule count differ, so the run exited 2 | Fixed. `scripts/saropa_rule_catalog.dart` prints the installed rule names and the package's alias map. Aliases and hyphenated names resolve to the current rule; other ids are reported as `unknown`, left out of the configuration and expected count, and give exit 1 |
| The resolved pass can stop early at saropa_lints' 1500 MB RSS ceiling | No change. Sampled peak of the resolved scan process was 1267 MB. A stop exits 2 through the `stopping early` marker, now covered by a test. `SAROPA_LINTS_MAX_RSS_MB` is read only by the analyzer plugin's startup in 17.14.1; `--max-memory-mb` moves the scan to a different engine with different messages |
| A trailing ignore was dropped when the code before it held an odd number of one quote character | Fixed. `scripts/modules/dart_comments.py` tracks strings, interpolation and block comments across the file |
| Ignore text inside triple-quoted strings was treated as a directive and rewritten | Fixed by the same tracking |
| `git ls-files` without `-z` lost non-ASCII file names | Fixed with `-z` and UTF-8 decoding. A scan of a non-ASCII file name also showed that Dart reads the stdin file list in the system code page, so the list is now encoded that way |

### Verification of the fixes

| Check | Result |
|-------|--------|
| `python -m unittest scripts.tests.test_stale_ignores` | 21 passed |
| Temporary scan of a non-ASCII file name with one known and one invented rule id | Known id live, invented id unknown |
| Full run on the repository | Exit 1; 132 entries: 46 live, 86 stale, 0 uncertain, 0 unknown, 0 not checked; `git status` unchanged for `scripts`, `lib`, `test`, `.github` and `CHANGELOG.md` |

The totals differ from 129, 45 and 84 because the sources changed between the runs: the previous and the new comment detection both find the same 132 entries in the current files.

## Stale ignore removal (2026-12-03)

### Preliminary checks

| Check | Result |
|-------|--------|
| `dart analyze scripts/saropa_rule_catalog.dart` | No issues; no change needed |
| Editor diagnostics, `base64_utils.dart` and `async_more_utils.dart` | Empty lists; an empty list does not prove the file was analyzed |
| Editor diagnostics, `json_utils.dart` | Four `avoid_stack_trace_in_production` entries whose line numbers match the file as it was before `bebce98c` (the commit that added the ignores), so they are an out-of-date snapshot. Removal in the editor is unverified. The saropa_lints plugin block in `analysis_options.yaml` is commented out |
| `release_gate` run 47224151680 (push of `b4cea13`) | The stale report step ran and completed: 125 entries, 41 live, 84 stale, 0 uncertain, 0 unknown. Its exit code 1 is the stale-found result, absorbed by `continue-on-error`. The workflow triggers on push and pull request to `main` only |

### Removal

The local report listed 93 stale entries in 43 files. 84 of them, in 41 files, are in the committed sources and are removed by this change; the other 9 sit in uncommitted code, where they were removed without being committed. In multi-rule directives only the stale id was removed. Comments that only justified a removed directive were deleted; rationales describing code behavior that no neighboring comment or dartdoc states were kept as plain comments.

The project configuration does not list `avoid_passing_self_as_argument` or `avoid_unnecessary_nullable_fields`. Evidence for removing their ignores, from the 17.14.1 rule sources and a temporary control scan:

| Rule | Evidence |
|------|----------|
| `avoid_passing_self_as_argument` | Reports a mutable self argument in a `lib/` control file in both modes and nothing in an identical file under `test/`; all three removed ignores were in a test file. With types resolved it also exempts `DateTime` receivers |
| `avoid_unnecessary_nullable_fields` | With `--resolve` reports a nullable field initialized from a non-null parameter and not one initialized by a nullable `this.x` formal, which is the shape of `BetweenResult.remaining` |

### Verification

| Check | Result |
|-------|--------|
| `python scripts/check_stale_ignores.py` on the working tree after removal | Exit 0; 48 entries, 48 live, 0 stale |
| `dart analyze` on the 43 edited files | No issues |
| `dart format --set-exit-if-changed` on the same files | 0 changed |
| `dart run saropa_lints scan` on the same files, before and after | Without `--resolve`: the same 2 findings (`prefer_list_first`, `prefer_list_last` in `ini_parser_utils.dart`). With `--resolve`: 0 and 0 |
| Same checks on a clean worktree of `557854ec` | `check_stale_ignores.py` exit 0 (41 entries, 41 live, 0 stale); `dart analyze` on the 41 changed Dart files: no issues |
| `flutter test --no-pub --concurrency=1` on the 51 test files named after or importing the changed files, same worktree | 1598 passed, 0 failed |
| `flutter test --no-pub --concurrency=1 test/datetime/date_time_calendar_day_extensions_test.dart` on the working tree | 14 passed, 0 failed |

As of 8:00 PM local time on 2026-12-03, GitHub had created no `release_gate` run for `557854ec`; githubstatus.com reported degraded Actions performance. The workflow has no `workflow_dispatch` trigger, so the CI run of the report on this commit is unverified.

The other 9 removals were committed afterward in `d37af9b2`. On a clean worktree of that commit: `check_stale_ignores.py` exit 0 (48 entries, 48 live, 0 stale); `dart analyze` on the three files, their tests and `test/datetime`: no issues; `flutter test --no-pub --concurrency=1` on 6 related test files: 578 passed, 0 failed.
