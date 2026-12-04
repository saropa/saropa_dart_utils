import 'package:material_ui/material_ui.dart';
import 'package:meta/meta.dart';
import 'package:saropa_dart_utils/datetime/date_constants.dart';
import 'package:saropa_dart_utils/datetime/date_time_calendar_day_extensions.dart';
import 'package:saropa_dart_utils/datetime/date_time_extensions.dart';

/// Extension on [DateTimeRange] to provide additional functionality
extension DateTimeRangeExtensions on DateTimeRange {
  /// Returns `true` if the [n]th occurrence of [dayOfWeek] in the given
  /// [month] falls within this date range.
  ///
  /// This method correctly handles ranges that span year boundaries. For example,
  /// a range from Nov 2023 to Feb 2024 will correctly check for occurrences in
  /// January 2024.
  ///
  /// If [isInclusive] is `true` (default), dates at the start/end boundaries
  /// are considered in range. If `false`, only dates strictly between start
  /// and end are considered.
  ///
  /// Example:
  /// ```dart
  /// // Range: Nov 15, 2023 to Feb 15, 2024
  /// final range = DateTimeRange(
  ///   start: DateTime(2023, 11, 15),
  ///   end: DateTime(2024, 2, 15),
  /// );
  /// // Check if 2nd Monday of January falls in range
  /// range.isNthDayOfMonthInRange(n: 2, dayOfWeek: DateTime.monday, month: 1); // true (Jan 2024)
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isNthDayOfMonthInRange({
    required int n,
    required int dayOfWeek,
    required int month,
    bool isInclusive = true,
  }) {
    // Validate month parameter
    if (month < DateConstants.minMonth || month > DateConstants.maxMonth) {
      return false;
    }

    // Iterate through each year within the range.
    // We no longer do an early-exit check on months because that fails
    // for ranges spanning year boundaries (e.g., Nov 2023 to Feb 2024).
    for (int year = start.year; year <= end.year; year++) {
      // Local midnight on the 1st of the target month in this candidate year.
      final DateTime monthStart = DateTime(year, month);
      // Last day of the month: one CALENDAR day before the 1st of the following
      // month. Bug fix: `subtract(Duration(days: 1))` is 24 elapsed hours, so
      // when the month's last day is a 23-hour spring-forward day (Europe/London,
      // Sunday Mar 31, 2024) it gave 23:00 on the day BEFORE, and a range
      // starting on that last day skipped the whole month.
      // month + 1 == 13 with the day omitted rolls to January 1 by design.
      final DateTime monthEnd = DateTime(year, month + 1).addCalendarDays(-1);

      // Skip this year if the entire month is outside the range
      if (monthEnd.isBefore(start) || monthStart.isAfter(end)) {
        continue;
      }

      // Use getNthWeekdayOfMonthInYear to get the date. monthStart already holds
      // this year and month, so reuse it instead of constructing it again.
      final DateTime? nthOccurrence = monthStart.getNthWeekdayOfMonthInYear(n, dayOfWeek);

      // Ensure the nth occurrence is within the target month
      if (nthOccurrence == null || nthOccurrence.month != month) {
        continue;
      }

      // Check if the nth occurrence is in range using isBetween for consistency
      if (nthOccurrence.isBetween(start, end, isInclusive: isInclusive)) {
        return true;
      }
    }

    // If we couldn't find the nth occurrence in any year within the range,
    return false;
  }

  /// Returns `true` if the given [date] is within this range.
  ///
  /// By default, this check is [isInclusive], meaning dates exactly equal to the
  /// range's start or end are considered within the range.
  ///
  /// Example:
  /// ```dart
  /// final range = DateTimeRange(
  ///   start: DateTime(2024, 1, 1),
  ///   end: DateTime(2024, 12, 31),
  /// );
  /// range.inRange(DateTime(2024, 6, 15)); // true
  /// range.inRange(DateTime(2024, 1, 1)); // true (inclusive by default)
  /// range.inRange(DateTime(2024, 1, 1), isInclusive: false); // false
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool inRange(DateTime date, {bool isInclusive = true}) =>
      date.isBetween(start, end, isInclusive: isInclusive);

  /// Returns `true` if [now] is within this range.
  ///
  /// By default, this check is [isInclusive], meaning if [now] equals the start
  /// or end of the range, it is considered within the range.
  ///
  /// NOTE: You can't really make date optional, even if looking for now,
  /// because of microsecond precision. So just cache DateTime.now()
  /// and pass it in for consistent results.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isNowInRange({DateTime? now, bool isInclusive = true}) {
    final DateTime resolvedNow = now ?? DateTime.now();

    return inRange(resolvedNow, isInclusive: isInclusive);
  }
}
