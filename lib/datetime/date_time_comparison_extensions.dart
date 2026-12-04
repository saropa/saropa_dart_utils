import 'package:material_ui/material_ui.dart';
import 'package:meta/meta.dart';
import 'package:saropa_dart_utils/datetime/date_time_calendar_day_extensions.dart';

/// Smallest possible duration unit, used for end-of-day precision.
/// Audited: 2026-06-12 11:26 EDT
const Duration _oneMicrosecond = Duration(microseconds: 1);

/// Extensions on [DateTime] for comparison, range, and equality checks.
extension DateTimeComparisonExtensions on DateTime {
  /// Checks if the date is in the future compared to the current date and time.
  ///
  /// Returns `true` if this date is after [now] (defaults to current time).
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isAfterNow([DateTime? now]) => isAfter(now ?? DateTime.now());

  /// Checks if the date is in the past compared to the current date and time.
  ///
  /// Returns `true` if this date is before [now] (defaults to current time).
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isBeforeNow([DateTime? now]) => isBefore(now ?? DateTime.now());

  /// Returns `false` if [other] is `null`, otherwise returns the result of
  /// comparing this [DateTime] with [other] using the `isBefore` method.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isBeforeNullable(DateTime? other) {
    if (other == null) {
      return false;
    }

    return isBefore(other);
  }

  /// Returns `false` if [other] is `null`, otherwise returns the result of
  /// comparing this [DateTime] with [other] using the `isAfter` method.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isAfterNullable(DateTime? other) {
    if (other == null) {
      return false;
    }

    return isAfter(other);
  }

  /// Checks if the date is in the current calendar year.
  ///
  /// Returns `true` if this date's year matches [now]'s year.
  /// Pass [now] to override the current time (useful for testing).
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isYearCurrent({DateTime? now}) => year == (now ?? DateTime.now()).year;

  /// Returns true if this date (date-only) is the same as or after [other].
  ///
  /// Compares only year/month/day — time components are ignored.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isSameDateOrAfter(DateTime other) {
    final DateTime selfDate = toDateOnly();
    final DateTime otherDate = other.toDateOnly();

    return !selfDate.isBefore(otherDate);
  }

  /// Returns true if this date (date-only) is the same as or before [other].
  ///
  /// Compares only year/month/day — time components are ignored.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isSameDateOrBefore(DateTime other) {
    final DateTime selfDate = toDateOnly();
    final DateTime otherDate = other.toDateOnly();

    return !selfDate.isAfter(otherDate);
  }

  /// Removes the time component from the [DateTime] object, returning only
  /// the date part (year, month, and day).
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  DateTime toDateOnly() => DateTime(year, month, day);

  /// Returns `true` if this [DateTime] is within the specified [range].
  ///
  /// When `year` is 0, this method checks if the month/day combination falls
  /// within the range for ANY year covered by the range. This correctly handles
  /// ranges that span year boundaries (e.g., Dec 2023 to Feb 2024).
  ///
  /// If [isInclusive] is `true` (default), the start and end dates of the range
  /// are included in the check. Returns `true` if [range] is `null`.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isAnnualDateInRange(DateTimeRange? range, {bool isInclusive = true}) {
    if (range == null) {
      return true;
    }

    if (year == 0) {
      for (int checkYear = range.start.year; checkYear <= range.end.year; checkYear++) {
        final DateTime dateInYear = DateTime(checkYear, month, day);

        // Skip years where this annual date does not exist: e.g. Feb 29 in a
        // non-leap year, which DateTime silently normalizes to Mar 1. Testing
        // the rolled-over Mar 1 would give a false match.
        if (dateInYear.month != month || dateInYear.day != day) {
          continue;
        }

        if (dateInYear.isBetween(
          range.start,
          range.end,
          isInclusive: isInclusive,
        )) {
          return true;
        }
      }

      return false;
    }

    return isBetweenRange(range, isInclusive: isInclusive);
  }

  /// Returns `true` if this [DateTime] is within the specified [range],
  /// `false` if [range] is `null`.
  ///
  /// If [isInclusive] is `true` (default), the start and end dates of the range
  /// are included in the check (closed interval). If `false`, only dates
  /// strictly between start and end are considered in range (open interval).
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isBetweenRange(DateTimeRange? range, {bool isInclusive = true}) {
    if (range == null) {
      return false;
    }

    return isBetween(range.start, range.end, isInclusive: isInclusive);
  }

  /// Returns `true` if this [DateTime] is between [start] and [end].
  ///
  /// If [isInclusive] is `true` (default), [start] and [end] are included
  /// in the check. If `false`, only dates strictly between them match.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isBetween(DateTime start, DateTime end, {bool isInclusive = true}) {
    if (isInclusive) {
      return (isAfter(start) || isAtSameMomentAs(start)) &&
          (isBefore(end) || isAtSameMomentAs(end));
    }

    return isAfter(start) && isBefore(end);
  }

  /// Returns true if this date is strictly after today (i.e., tomorrow or
  /// later).
  ///
  /// "Today" is [now]'s calendar day in [now]'s own kind: a UTC [now] ends the
  /// day at UTC midnight, a local one at local midnight. This value is compared
  /// against that boundary as an instant, whatever its own kind.
  ///
  /// Pass [now] to override the current time (useful for testing).
  ///
  /// Example:
  /// ```dart
  /// final now = DateTime.utc(2026, 6, 15, 12);
  /// DateTime.utc(2026, 6, 16).isDateAfterToday(now: now); // true
  /// DateTime.utc(2026, 6, 15, 23).isDateAfterToday(now: now); // false
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isDateAfterToday({DateTime? now}) {
    final DateTime currentNow = now ?? DateTime.now();

    // Bug fix: truncating with the plain `DateTime(...)` constructor turned a
    // UTC `now` into LOCAL midnight of its UTC date, moving the end of today by
    // the host offset. Truncate in `now`'s kind instead.
    final DateTime startOfToday = currentNow.startOfDayInKind;
    // Bug fix: `startOfToday.add(Duration(days: 1))` is 24 elapsed hours, which
    // is 23:00 today on a 25-hour fall-back day (so 23:30 today counted as
    // "after today") and 01:00 tomorrow after a 23-hour day (so 00:30 tomorrow
    // did not). Tomorrow's local midnight comes from calendar fields instead.
    // Re-truncated after the step: where a zone skips today's midnight,
    // startOfToday is 01:00 and that hour would otherwise move the boundary to
    // 01:00 tomorrow.
    final DateTime startOfTomorrow = startOfToday.addCalendarDays(1).startOfDayInKind;
    final DateTime endOfToday = startOfTomorrow.subtract(_oneMicrosecond);

    return isAfter(endOfToday);
  }

  /// Returns `true` if this [DateTime] matches the current date (today).
  ///
  /// Pass [now] to override the current time (useful for testing). If
  /// [ignoreYear] is `true`, the year is excluded from the comparison.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isToday({DateTime? now, bool ignoreYear = false}) {
    final DateTime resolvedNow = now ?? DateTime.now();
    final bool isSameDayAndMonth = resolvedNow.day == day && resolvedNow.month == month;

    return isSameDayAndMonth && (ignoreYear || resolvedNow.year == year);
  }

  /// Checks if the current [DateTime] has the same date (year, month, day)
  /// as another [DateTime].
  ///
  /// Returns `true` when year, month, and day all match.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isSameDateOnly(DateTime other) =>
      year == other.year && month == other.month && day == other.day;

  /// Checks if the current [DateTime] has the same day and month as another
  /// [DateTime].
  ///
  /// Returns `true` when month and day match, ignoring year.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isSameDayMonth(DateTime other) => month == other.month && day == other.day;

  /// Checks if the current [DateTime] has the same month as another
  /// [DateTime].
  ///
  /// Returns `true` when the month values match.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isSameMonth(DateTime other) => month == other.month;
}
