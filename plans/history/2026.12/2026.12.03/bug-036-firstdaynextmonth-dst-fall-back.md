# BUG-036: `firstDayNextMonth()` — returns the first of the SAME month across a late-month DST fall-back

**File:** `lib/datetime/date_time_utils.dart`
**Severity:** 🟡 Medium
**Category:** Edge Case
**Status:** Closed

---

## Summary

In a time zone whose clocks fall back between the 28th and the end of a 31-day month (Europe in late October of some years), the result is the 1st of the input month.

---

## Attribution Evidence

```bash
grep -rn "firstDayNextMonth" lib/
# lib/datetime/date_time_utils.dart:291
```

---

## Reproduction

Host time zone Europe/London (derived from the source and jiffy 6.4.5; not executed under that zone):

```dart
DateTimeUtils.firstDayNextMonth(month: 10, year: 2018);
// ACTUAL: DateTime(2018, 10, 1)   EXPECTED: DateTime(2018, 11, 1)
```

---

## Root Cause

The method computes `DateTime(year, month, 28).addDays(4)`. `addDays` goes through Jiffy, whose `add(days:)` adds a fixed `Duration` (96 hours here). With a 25-hour day inside the window, a 31-day month lands at 23:00 on the 31st, and `DateTime(result.year, result.month)` truncates to the input month.

---

## Suggested Fix

```dart
// Field arithmetic: month 13 rolls into January, no elapsed-time math.
return DateTime(year, month + 1);
```

---

## Missing Tests

A DST-zone case for a late-October fall-back, and December rollover.

---

## Changes Made

- `firstDayNextMonth` returns `DateTime(year, month + 1)` (field arithmetic).
- `DateTimeUtils.tomorrow` steps with `addCalendarDays(1)`.
- Test: `test/datetime/date_time_utils_test.dart`.

---

## Commits

- `6975d5b` (fix, tests, CHANGELOG)
