# saropa_lints diagnostics cleanup

`MonthWeekdayUtils.lastWeekdayOfMonth` stepped back from the month end with fixed 24-hour `Duration`s on a local `DateTime`, so a step across a DST change returned 01:00, or 23:00 of the previous day. Seven library files also carried `avoid_datetime_constructor`, `move_variable_closer_to_its_usage` or `document_analyzer_ignore_rationale` diagnostics.

## Defects

| Defect | Location | State |
|--------|----------|-------|
| Wrong time or date across a DST change | `lib/datetime/month_weekday_utils.dart` | Fixed |
| `avoid_datetime_constructor` on intentional rollovers | `month_weekday_utils.dart`, `month_weekday_named_extensions.dart`, `period_split_utils.dart` | Cleared |
| `move_variable_closer_to_its_usage` | `resource_pool_utils.dart`, `duration_format_utils.dart`, `cron_utils.dart` | Cleared |
| `document_analyzer_ignore_rationale` | `json_utils.dart` | Cleared |
| `require_ignore_comment_plugin_prefix` on the four new `avoid_datetime_constructor` ignores | the three files in the second row | Cleared |

## Changes

- `lastWeekdayOfMonth` builds both the month end and the result from calendar fields and returns local midnight (the step back now goes through `addCalendarDays`; see the follow-up). The `last*` helpers of `DayInMonthCalculations` delegate to it.
- Intentional `DateTime` rollovers carry a reasoned `saropa_lints/avoid_datetime_constructor` ignore.
- Three declarations moved next to their first use, with no behavior change.
- The `unused_result` ignores in `JsonUtils` carry their rationale on the ignore line.
- Tests added: two pinned DST cases (October 2005, March 2025) and one `formatDuration` millisecond case.
- `CHANGELOG.md` updated.

## Tests

Command:

```
flutter test --no-pub test/datetime/month_weekday_utils_test.dart test/datetime/month_weekday_named_extensions_test.dart test/datetime/period_split_utils_test.dart test/datetime/duration_format_parse_test.dart test/async/resource_pool_utils_test.dart test/parsing/cron_utils_test.dart test/json/json_decode_helpers_test.dart test/json/json_utils_test.dart
```

Result: 122 passed, 0 failed, on a Windows host in Eastern Standard Time.

DST coverage depends on the host time zone. A reimplementation of the earlier algorithm, run over the sweep range (1990 to 2035) on the Eastern host, failed the sweep conditions for 71 year, month and weekday combinations. UTC has no transitions, so under UTC the sweep and both pinned cases cannot distinguish the earlier algorithm from the fixed one. At the time of this run no workflow in `.github/workflows` set `TZ`; the follow-up below adds a `TZ=Europe/London` job. The March 2025 case distinguishes the two only under EU rules and was not run on such a host.

## Analyzer results

Command, run from the repository root:

```
dart run saropa_lints scan . --files <files> --format json
```

Files: the seven changed library files, `month_weekday_utils_test.dart` and `duration_format_parse_test.dart`.

The first run reported 4 `require_ignore_comment_plugin_prefix` diagnostics and none of the three original rules. After the prefix was added, the second run reported 0 diagnostics. `dart analyze` was not run.

## Remaining limits

The items in this section were resolved by the follow-up below, except the size limits.

- `splitByMonth` builds boundaries with the local `DateTime` constructor even for UTC inputs. For `DateTime.utc(2024, 1, 15)` to `DateTime.utc(2024, 2, 1)` on the Eastern host, the single returned segment has a local start and a UTC end.
- The DST regression tests do not protect the fix in a UTC test run.

Found by static review in surrounding code, not reproduced and not fixed:

- Fixed 24-hour steps on local dates remain in `isNthDayOfMonthInRange` (`date_time_range_utils.dart`), `nextDay` and `prevDay` (`date_time_extensions.dart`), and `isDateAfterToday` (`date_time_comparison_extensions.dart`).
- `cron_utils.dart` `_parsePart` accepts an out-of-range stepped start such as `60/5` inside a list, and treats `a/1` as `a` alone.
- `formatDuration` gives wrapped positive components for negative durations.
- `ResourcePool.close` skips the remaining idle resources when one disposer throws.
- Several touched files and functions exceed the project size limits.

No bug report is closed by this work.

## Follow-up: hardening and `addCalendarDays`

### Reproduction

Each item was reproduced with a failing test before the fix, on the Windows host in US Eastern time. The `isNthDayOfMonthInRange` case only reproduces where the month's last day is a 23-hour day (Europe/London, Mar 31, 2024). It passed on the Eastern host before and after the fix and depends on the new CI job to fail against the old code.

| Item | Before | After |
|------|--------|-------|
| `nextDay()` from local midnight Nov 1, 2026 (25-hour day) | Nov 1 | Nov 2 |
| `prevDay()` from Mar 9, 2026 | Mar 7 (skipped the 23-hour Mar 8) | Mar 8 |
| `nextDay(isStartOfDay: false)` from Oct 31, 2026 12:00 | Nov 1 11:00 | Nov 1 12:00 (behavior change) |
| `isDateAfterToday` at 23:30 on Nov 1, 2026 | true | false |
| `isDateAfterToday` at 00:30 on Mar 9, 2026 (now Mar 8) | false | true |
| `isNthDayOfMonthInRange` 5th Sunday of March, range from Mar 31, 2024 (London) | month skipped | found (not run on a London host) |
| `splitByMonth` with UTC input | local boundaries next to a UTC end | UTC boundaries (behavior change) |
| `formatDuration(-90 min)` | `23h 30m` | `-1h 30m` (behavior change) |
| `CronSchedule.tryParse('1,60/5 * * * *')` | accepted, minutes `{1}` | `null` |
| `CronSchedule.tryParse('55/1 * * * *')` minutes | `{55}` | `{55..59}` (behavior change) |
| `ResourcePool.close` with the first disposer throwing | later idle resources never disposed | all disposed, then the first error rethrown |

### Helper decision

No existing equivalent preserves the time of day across DST: the public `addDays` (Jiffy) moved Oct 31, 2026 12:00 to Nov 1 11:00 on the Eastern host. Private calendar-field `_addDays` copies exist in `business_calendar_utils.dart`, `quiet_hours_utils.dart`, `recurrence_iterator_utils.dart` and `sla_calculator_utils.dart`. A public `DateTime.addCalendarDays(int days)` was added in `lib/datetime/date_time_calendar_day_extensions.dart`, exported from the package entry point. It keeps the time of day and the UTC/local kind. It is used by `nextDay`, `prevDay`, `isDateAfterToday`, `isNthDayOfMonthInRange` and `lastWeekdayOfMonth`. `splitByMonth` used it at this stage and no longer does (see the second follow-up). The private copies were not migrated at this stage; the second follow-up migrates the recurrence iterator's copy.

### CI

The `ci` workflow (`.github/workflows/main.yaml`) gained a `dst-zone-tests` job that runs `flutter test test/datetime` with `TZ=Europe/London`. The existing default-zone job is unchanged. The job has not run yet.

### Verification

- Tests: `flutter test --no-pub` on 13 files (the five new or changed test files plus `month_weekday_utils_test`, `month_weekday_named_extensions_test`, `date_time_range_utils_test`, `date_time_comparison_extensions_test`, `period_split_utils_test`, `date_time_extensions_test`, `resource_pool_utils_test`, `duration_clock_format_extensions_test`). Result: 641 passed, 0 failed, Eastern host. No existing assertion needed changes.
- `dart analyze` on the 15 changed Dart files: no issues.
- `dart run saropa_lints scan . --files <15 files> --format json`: 1 `prefer_trailing_comma_always` in `duration_format_utils.dart`, fixed; the rescan reported 0.
- A medium code review gave 6 findings. Applied: `_formatMagnitude` cut to the 20-line limit, the overflow limit for the most negative `Duration` documented, and the `nextDay`/`prevDay` comments shortened and corrected (truncation still yields local midnight for UTC input). Not applied: the pre-existing 24-hour steps in `isTomorrow`, `isYesterday` and `isOlderThanYesterday`, the UTC-to-local truncation in `nextDay`/`prevDay`, and `-0s 500ms` for a sub-second negative with milliseconds shown (this keeps the existing positive layout, `0s 500ms`).

### Remaining limits

The first two items were resolved by the second follow-up below.

- `isTomorrow`, `isYesterday` and `isOlderThanYesterday` (`date_time_relative_predicate_predicates.dart`) still step 24 elapsed hours.
- `nextDay`/`prevDay` with `isStartOfDay: true` return local midnight for UTC input.
- `date_time_extensions.dart` (230 lines) and `_parsePart` in `cron_utils.dart` exceed the size limits.
- The Europe/London cases were not run locally: setting `TZ` does not change the Windows Dart VM's zone.
## Second follow-up: relative predicates, helper consolidation, settled edge cases, calendar months

### Reproduction and fixes

Each fixed item was reproduced with a failing test first, on the Windows host in US Eastern time (6 failures in `relative_predicate_dst_test.dart`, 1 in `recurrence_dst_test.dart`, 1 UTC-boundary case). The Europe/London variants of the same cases were not run on a London host.

| Item | Before | After |
|------|--------|-------|
| `DateTime(2026, 11, 2).isTomorrow(now: DateTime(2026, 11, 1))` (25-hour day) | false | true |
| `DateTime(2026, 3, 8, 12).isTomorrow(now: Mar 7 23:30)` | false (skipped the 23-hour day) | true |
| `DateTime(2026, 3, 8, 12).isYesterday(now: Mar 9 00:30)` | false | true |
| `DateTime(2026, 10, 31).isYesterday(now: Nov 1 23:30)` | false | true |
| `DateTime(2026, 11, 1, 0, 30).isOlderThanYesterday(now: Nov 2 12:00)` | true | false |
| `DateTime(2026, 3, 7, 23, 30).isOlderThanYesterday(now: Mar 9 12:00)` | false | true |
| `DateTime.utc(2026, 6, 14, 2).isOlderThanYesterday(now: DateTime.utc(2026, 6, 15, 12))` | true (local-midnight boundary) | false (behavior change; `isOlderThanToday` likewise) |
| Weekly `expandRecurrence` from Sun Mar 1, 2026 02:30, third occurrence | Mar 15 03:30 | Mar 15 02:30 |
| `DateTime.utc(2026, 3, 7, 15).nextDay()` | local Mar 8 00:00 | `DateTime.utc(2026, 3, 8)` (behavior change; `prevDay` and `generateDayList` likewise) |
| `formatDuration(500 ms, isIncludeMilliseconds: true)` | `0s 500ms` (`-0s 500ms` when negative) | `500ms` / `-500ms` (behavior change) |
| `splitByMonth` with a UTC `start` and a local `end` | last segment ended with the local value; end month read from local fields | `end` converted to `start`'s kind first; every value shares one kind (behavior change) |
| `splitByMonth` month end where midnight on the 1st is skipped (America/Asuncion, Oct 1, 2023) | 01:00 on the last day | 00:00 (by reasoning; not reproducible in US Eastern or London) |

`isTomorrow`/`isYesterday` compare against a UTC date built from `now`'s calendar fields, so no DST rule can move it. The `isOlderThan*` boundaries are built from calendar fields in `now`'s kind.

### Settled behavior

- `nextDay`/`prevDay` (default `isStartOfDay: true`): UTC in, UTC midnight out; local unchanged. Their dartdoc never promised local midnight.
- `formatDuration`: the zero label appears only when no unit is shown; sub-millisecond remainders are dropped, so -500 µs is the unsigned `0s`.
- `addCalendarDays` on a nonexistent spring-forward wall time: the result is what the `DateTime` constructor gives for those fields, which on the Dart VM is forward by the gap (Mar 7, 2026 02:30 + 1 day = Mar 8 03:30, verified on the Eastern host). The test asserts the forward move only where the running zone has the gap.
- `splitByMonth` with mixed kinds: `start`'s kind wins; `end` becomes the same instant in that kind.

### Helper decision

- `recurrence_iterator_utils.dart`: the private `_addDays` had the `addCalendarDays` contract (all fields rebuilt, UTC kept), so it was removed and the callers use `addCalendarDays`. The only difference is `days == 0`, where `addCalendarDays` returns the value unchanged.
- `business_calendar_utils.dart`, `quiet_hours_utils.dart`, `sla_calculator_utils.dart`: the private `_addDays` copies are kept (the third follow-up replaces the `_dateOnly` copies in the last two). They reset every step to midnight, while `addCalendarDays` keeps the time of day. In a zone whose DST change skips local midnight, `_dateOnly` can return 01:00 and `addCalendarDays` would carry it into every later day. UTC handling matches (the business calendar always works in local midnight). Each copy carries a comment with the reason.
- `addCalendarMonths` was not added. The existing Jiffy-backed `addMonths` already clamps to the target month's last day (Jan 31, 2024 + 1 = Feb 29), keeps time of day to the microsecond and the UTC/local kind, handles negative months and year boundaries, and keeps noon at noon across US DST (probe on the Eastern host). `addMonths` behavior is unchanged; its dartdoc now states the contract and `test/datetime/add_months_calendar_contract_test.dart` pins it. `CODE_INDEX.md` lists `addMonths` as the calendar-month step.

### London-zone run

Not possible on this host: no WSL distribution is installed and Docker is absent, and the Windows Dart VM ignores `TZ`. A static audit of all 47 files in `test/datetime` for Europe/London assumptions found no assertion expected to fail. Assertions were checked by pattern search and reading the matching sections, not line by line. It flagged one library hazard no test covered at that stage: `relative_date_bucket_utils.dart` took `difference().inDays` between local midnights, which is one day low across a spring-forward change. Fixed in the third follow-up.

### Verification

- Tests: `flutter test --no-pub` on 11 files (`relative_predicate_dst_test`, `recurrence_dst_test`, `dst_day_step_regression_test`, `date_time_calendar_day_extensions_test`, `duration_format_parse_test`, `add_months_calendar_contract_test`, `date_time_extensions_test`, `date_time_arithmetic_extensions_test`, `period_split_utils_test`, `recurrence_iterator_utils_test`, `date_time_relative_predicate_extensions_test`). Result: 592 passed, 0 failed, Eastern host. One existing assertion changed: `-0s 500ms` became `-500ms`.
- `dart analyze` on the 16 changed Dart files: no issues.
- `dart run saropa_lints scan . --files <16 files> --format json`: 0 diagnostics.
- `dart format`: applied to the changed files.
- A medium code review gave 6 findings. Applied: the `splitByMonth` month end built from fields (not `addCalendarDays`); weekly recurrence time of day taken from `start`; `isOlderThan*` boundaries in `now`'s kind; `_secondsPart` reuses `_formatUnit` instead of a nested ternary. Not applied: (a) `date_time_extensions.dart` (253 lines) and `date_time_arithmetic_extensions.dart` (210 lines) exceed the 200-line limit, and splitting them is a restructure that was not requested; (b) a shared public same-kind `dateOnly` helper to replace `_midnightSameKind` and the `_dateOnly` copies would be new public API that was not requested. The pre-existing nested ternary on the last line of `_formatMagnitude` was left unchanged.

### Remaining limits

The first two items were resolved by the third follow-up.

- `generateDayList(isStartOfDay: false)` chained `nextDay`, so a time pushed forward by a spring-forward gap stayed shifted for later days.
- `relative_date_bucket_utils.dart` day counts across spring-forward (above).
- Size limits: `date_time_extensions.dart`, `date_time_arithmetic_extensions.dart`.
- The `addMonths` contract depends on Jiffy; the pinning tests are the guard.

## Third follow-up: remaining DST items, skipped midnights, `startOfDayInKind`

### Reproduction and fixes

The first two rows were reproduced with failing tests before the fix (4 failures) on the Windows host in US Eastern time. The other rows were found by reading the code; the zones that expose them cannot be selected on this host, so they are neither reproduced nor verified against such a zone.

| Item | Before | After |
|------|--------|-------|
| `relativeDateBucket(DateTime(2026, 3, 8), DateTime(2026, 3, 9))` | `today` | `yesterday` |
| `DateTime(2026, 3, 7, 2, 30).generateDayList(4, isStartOfDay: false)`, third and fourth entries | 03:30 | 02:30 |
| `isDateAfterToday` where today's midnight is skipped | boundary at 01:00 tomorrow | next midnight (by reasoning) |
| `lastWeekdayOfMonth` stepping back from a skipped month-end midnight | 01:00 | 00:00 (by reasoning) |
| `prevDay` on the day after a skipped date (Pacific/Apia, Dec 31, 2011) | returns Dec 31 | Dec 29 (by reasoning) |

`relativeDateBucket` now counts between UTC dates built from the calendar fields. `generateDayList(isStartOfDay: false)` takes each entry's time of day from the start value and its day offset from the previous entry's date, so a skipped date is not listed twice. The midnight path is unchanged.

### Helper decision

- No public equivalent existed: `startOfDay` and `toDateOnly()` always return a local value. `DateTime.startOfDayInKind` was added to `date_time_calendar_day_extensions.dart`, which the package entry point already exports.
- Replaced: `_midnightSameKind` (`date_time_extensions.dart`) and the `_dateOnly` copies in `quiet_hours_utils.dart` and `sla_calculator_utils.dart`.
- Kept, different semantics: `_dateOnly` in `business_calendar_utils.dart`, `billing_cycle_utils.dart` and `calendar_heatmap_utils.dart` (local even for UTC input); `_toDateOnly` in `simple_relative_day_utils.dart` and `_shiftCalendarDay` (always UTC); `_midnightInKindOf` (takes a day offset applied in the same construction); `_monthStart`/`_monthEnd` (month boundaries); `_dateWith` and `_atMinute` (set a time of day); the `_addDays` copies (day shift).
- Local-only inline truncations in `date_time_list_extensions.dart`, `date_time_business_days_utils.dart`, and the public `startOfDay` and `toDateOnly()`, were left unchanged.

### Skipped-midnight tests

`test/datetime/skipped_midnight_zone_test.dart` pins America/Havana (Mar 8, 2026), America/Santiago (Sep 6, 2026), America/Asuncion (Oct 1, 2023), Asia/Beirut (Mar 31, 2024) and Pacific/Apia (Dec 30, 2011). The assertions hold in every zone and can only fail against faulty code under the named zone. They have passed only in US Eastern, where they are trivial. No CI job sets these zones, and the zone transition dates have not been checked against a host running them.

### Verification

- Tests: `flutter test --no-pub test/datetime`: 1669 passed, 0 failed, Eastern host. `test/tool/suggest_saropa_utils_test.dart`: 98 passed. No existing assertion changed.
- `dart analyze` on the 11 changed Dart files: no issues.
- `dart run saropa_lints scan . --files <11 files> --format json`: 0 diagnostics.
- `dart format`: applied to the changed files.
- A medium code review gave 6 findings. Applied: the `prevDay` skipped-date case; the `relativeDateBucket` dartdoc now states that future dates return `older` (behavior pinned by an existing test, unchanged); the `CHANGELOG.md` maintenance note reworded. Not applied: (a) `isDateAfterToday` builds a local boundary for a UTC `now`; this predates the change and altering it is a behavior change outside this scope; (b) `quietUntil` in the repeated fall-back hour, below; (c) `date_time_extensions.dart` (274 lines) exceeds the 200-line limit; files were not split.

### Remaining limits

The first three items were resolved by the fourth follow-up below.

- `QuietHours.quietUntil` can return an instant before its input in the repeated fall-back hour. Reproduced on the Eastern host: window 01:00-01:45, input the second 01:30 (EST) on Nov 1, 2026, result 01:45 EDT. Not fixed.
- `isDateAfterToday` with a UTC `now` ends today at local midnight of the UTC date.
- `BusinessCalendar.previousBusinessDay` steps with a single calendar day and, by reading, cannot pass a skipped date (Pacific/Apia, Dec 31, 2011). Not reproduced.
- Size limits: `date_time_extensions.dart`, `date_time_comparison_extensions.dart` (224 lines).

## Fourth follow-up: repeated fall-back hour, UTC `now`, skipped date

### Reproduction and fixes

The first two rows were reproduced with failing tests before the fix (5 failures: 2 quiet-hours, 3 `isDateAfterToday`) on the Windows host in US Eastern time. The third row was not reproduced: the host zone cannot be changed for the Dart VM.

| Item | Before | After |
|------|--------|-------|
| `quietUntil`, window 01:00-01:45, input the second 01:30 on Nov 1, 2026 | 01:45 EDT, before the input | 01:45 EST |
| `DateTime.utc(2026, 6, 16, 0, 30).isDateAfterToday(now: DateTime.utc(2026, 6, 15, 12))` | false (boundary at local midnight) | true (behavior change; boundary at UTC midnight) |
| `BusinessCalendar.previousBusinessDay` from Dec 31, 2011 in Pacific/Apia, default weekend | rebuilds Dec 31 forever (by reading) | steps to Dec 29 (by reasoning) |

- `quietUntil`: when the computed window end is not after the input, it is moved forward by the difference between the two UTC offsets, which is the length of the repeat.
- `isDateAfterToday`: today is truncated with `startOfDayInKind`. A local `now` is unchanged.
- Skipped date: `previousBusinessDay`, backward `BusinessCalendar.addBusinessDays` and the weekend-only `addBusinessDays` now step with `prevDay`; the weekend-only function steps forward with `nextDay`. Reasoning: in that zone `DateTime(2011, 12, 30)` is pushed forward to Dec 31, so the old step from Dec 31 returned Dec 31. `prevDay` detects an unchanged day number and steps two calendar days, giving Dec 29. A zone that skipped two consecutive dates would not be covered.
- Sibling loops: `nextBusinessDay`, `businessDaysBetween`, `businessDaysIn` and `dateRange` step forward only, where a pushed-forward date still advances. They were not changed.

### Verification

- Tests: `flutter test --no-pub -j 1` on 8 files (`quiet_hours_utils_test`, `date_time_comparison_extensions_test`, `skipped_midnight_zone_test`, `business_calendar_utils_test`, `date_time_business_days_test`, `date_time_extensions_test`, `dst_day_step_regression_test`, `sla_calculator_utils_test`): 554 passed, 0 failed, Eastern host. `quiet_hours_utils_test` was rerun after the review edits: 14 passed.
- No full-project test run and no test folder run was made for this follow-up. `tool/` and extension tests were not run.
- `dart analyze` on the 7 changed Dart files: no issues.
- `dart run saropa_lints scan . --files <7 files> --format json`: 0 diagnostics.
- `dart format`: applied to the changed Dart files.
- A medium code review gave 5 findings and no important bug. Applied: the exact-end and chaining tests now cover the Europe/London offsets and mark other zones as skipped; the sweep test nesting was flattened. Not applied: (a) a platform that resolves a repeated wall time to its second occurrence would overshoot for a first-pass input; not observed on this host and outside the reported defect; (b) a holiday listed for a skipped date lands on the following day; this predates the change; (c) file size limits, since files were not split.

### Remaining limits

- Items (a) and (b) above.
- The skipped-date tests only bite in Pacific/Apia; a regression there hangs instead of failing.
- Size limits: `date_time_extensions.dart`, `date_time_comparison_extensions.dart`, `skipped_midnight_zone_test.dart`.

