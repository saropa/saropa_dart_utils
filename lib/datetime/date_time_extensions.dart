import 'package:meta/meta.dart';
import 'package:saropa_dart_utils/datetime/date_constants.dart';
import 'package:saropa_dart_utils/datetime/date_time_arithmetic_extensions.dart';
import 'package:saropa_dart_utils/datetime/date_time_calendar_day_extensions.dart';
import 'package:saropa_dart_utils/datetime/date_time_utils.dart';
import 'package:saropa_dart_utils/int/int_string_extensions.dart';

// Re-export split files for backward compatibility
export 'date_time_arithmetic_extensions.dart';
export 'date_time_calendar_extensions.dart';
export 'date_time_comparison_extensions.dart';

/// Error message for year values exceeding the maximum.
const String _yearExceedsMaxMessage = '[year] must be <= 9999';

/// Extensions on the [DateTime] class to provide additional functionality.
extension DateTimeExtensions on DateTime {
  /// Returns the date of the [n]th occurrence of [dayOfWeek] within the
  /// current instance's month and year, or `null` if it does not exist
  /// (e.g., 5th Friday in February).
  ///
  /// [n] is the desired occurrence (e.g., 1 for the 1st, 2 for the 2nd).
  /// [dayOfWeek] is the day of the week (e.g., [DateTime.monday]).
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  DateTime? getNthWeekdayOfMonthInYear(int n, int dayOfWeek) {
    if (n < 1) {
      return null;
    }

    final int firstWeekday = DateTime(year, month).weekday;

    final int offset =
        (dayOfWeek - firstWeekday + DateConstants.daysPerWeek) % DateConstants.daysPerWeek;

    // Compute the target day-of-month directly and let DateTime normalize any
    // overflow into the next month (caught by the month check below). Calendar
    // fields, NOT `add(Duration(days: ...))`: a fixed-day Duration step on a
    // LOCAL DateTime drifts off midnight across a DST boundary and a fall-back
    // (25h) day can push the result back onto the previous calendar day.
    final int targetDay = 1 + offset + (n - 1) * DateConstants.daysPerWeek;
    final DateTime nthOccurrence = DateTime(year, month, targetDay);
    if (nthOccurrence.month != month) {
      return null;
    }

    return nthOccurrence;
  }

  /// Returns `true` if the date (of birth) is under 13 years old.
  ///
  /// This is useful for determining non-child content access based on
  /// the Children's Online Privacy Protection Act (COPPA).
  ///
  /// [today] can be optionally provided to specify the date to compare
  /// against. If not provided, the current date is used.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isUnder13({DateTime? today}) {
    final DateTime resolvedToday = today ?? DateTime.now();

    if (isAfter(resolvedToday)) {
      return false;
    }

    final DateTime thirteenthBirthday = addYears(DateConstants.coppaMinAge);

    return resolvedToday.isBefore(thirteenthBirthday);
  }

  /// Returns a list of [DateTime] objects for consecutive days.
  ///
  /// Starts from `this` and generates [days] number of dates. If
  /// [isStartOfDay] is `true` (default), each date after the first is set to
  /// midnight; the first entry is always `this`, unchanged.
  ///
  /// When [isStartOfDay] is `false`, each date keeps the wall-clock time of
  /// `this`. A day on which that time does not exist (a clock-change gap) gets
  /// the shifted time for that day only.
  ///
  /// NOTE: returns an empty list when [days] is 0.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  List<DateTime> generateDayList(int days, {bool isStartOfDay = true}) {
    DateTime currentDate = this;

    return List<DateTime>.generate(
      days,
      (_) {
        final DateTime result = currentDate;
        // Midnight lists can chain, since truncation discards any shift. A
        // kept time of day must come from `this`: chaining it carried a
        // gap-shifted hour (02:30 -> 03:30) into every later day.
        if (isStartOfDay) {
          currentDate = result.nextDay();
        } else {
          currentDate = _nextDayAtTimeOf(this, result);
        }

        return result;
      },
    );
  }

  /// Returns the previous day.
  ///
  /// This method calculates the day before the current [DateTime] object.
  /// It handles month and year changes correctly.
  /// [isStartOfDay] if true, returns the previous day at 00:00:00.
  /// If false, keeps this value's wall-clock time on the previous calendar day
  /// (not exactly 24 elapsed hours earlier, which differs across DST).
  ///
  /// The result keeps this value's kind: a UTC input yields UTC (midnight UTC
  /// when [isStartOfDay] is true), a local input yields local.
  ///
  /// Example:
  /// ```dart
  /// DateTime.utc(2026, 3, 8, 15).prevDay(); // 2026-03-07 00:00Z
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  DateTime prevDay({bool isStartOfDay = true}) {
    // Bug fix: a 24h Duration step from midnight after a 23-hour DST day landed
    // two days back, skipping the short day. Step by calendar day instead.
    DateTime result = addCalendarDays(-1);
    // A zone that skipped a whole date (Pacific/Apia, Dec 30, 2011) pushes the
    // missing date forward onto this one, so "previous" would return today and a
    // backward loop would never end. Step over the missing date.
    if (result.day == day) {
      result = addCalendarDays(-2);
    }

    // Truncate in the input's kind so a UTC value does not come back local.
    return isStartOfDay ? result.startOfDayInKind : result;
  }

  /// Returns the next day.
  ///
  /// This method calculates the day after the current [DateTime] object.
  /// It handles month and year changes correctly.
  /// [isStartOfDay] if true, returns the next day at 00:00:00.
  /// If false, keeps this value's wall-clock time on the next calendar day
  /// (not exactly 24 elapsed hours later, which differs across DST).
  ///
  /// The result keeps this value's kind: a UTC input yields UTC (midnight UTC
  /// when [isStartOfDay] is true), a local input yields local.
  ///
  /// Example:
  /// ```dart
  /// DateTime.utc(2026, 3, 7, 15).nextDay(); // 2026-03-08 00:00Z
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  DateTime nextDay({bool isStartOfDay = true}) {
    // Bug fix: a 24h Duration step from midnight on a 25-hour DST day landed at
    // 23:00 the same day, returning the input date. Step by calendar day.
    final DateTime result = addCalendarDays(1);

    // Truncate in the input's kind so a UTC value does not come back local.
    return isStartOfDay ? result.startOfDayInKind : result;
  }

  /// Checks if the current year is a leap year using
  /// [DateTimeUtils.isLeapYear].
  ///
  /// Returns:
  ///   bool: True if the year is a leap year, false otherwise.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isLeapYear() => DateTimeUtils.isLeapYear(year: year);

  /// Gets the start date of the year.
  ///
  /// Returns:
  ///   DateTime: The first day of the year.
  ///
  /// Throws:
  ///   ArgumentError: If the year is greater than 9999.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  DateTime get yearStart {
    if (year > DateConstants.maxYear) {
      throw ArgumentError(_yearExceedsMaxMessage);
    }

    return DateTime(year);
  }

  /// Gets the end date of the year.
  ///
  /// Returns:
  ///   DateTime: The last day of the year.
  ///
  /// Throws:
  ///   ArgumentError: If the year is greater than 9999.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  DateTime get yearEnd {
    if (year > DateConstants.maxYear) {
      throw ArgumentError(_yearExceedsMaxMessage);
    }

    return DateTime(year, DateTime.december, DateConstants.decemberLastDay);
  }

  /// Checks if the current time is exactly midnight (00:00:00.000000).
  ///
  /// All time components — including milliseconds and microseconds — must be
  /// zero. A time of 00:00:00.001 is not considered midnight.
  ///
  /// Returns:
  ///   bool: True if the time is exactly midnight, false otherwise.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get isMidnight =>
      hour == 0 && minute == 0 && second == 0 && millisecond == 0 && microsecond == 0;

  /// Ignores the year of the current [DateTime] and returns a new [DateTime]
  /// with the specified [setYear].
  ///
  /// Requires `month` and `day` to be set in the current [DateTime].
  ///
  /// Returns null if the date is invalid in [setYear] — for example, when
  /// this is February 29 (a leap day) and [setYear] is not a leap year.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  DateTime? toDateInYear(int setYear) {
    if (month == DateTime.february && day == DateConstants.daysInFebLeapYear) {
      final bool isTargetLeap = DateTimeUtils.isLeapYear(year: setYear);
      if (!isTargetLeap) {
        return null;
      }
    }

    // ignore: saropa_lints/avoid_datetime_constructor, saropa_lints/avoid_datetime_constructor_unvalidated -- month/day/time come from this valid DateTime; only the year changes, and Feb 29 into a non-leap year returns null above
    return DateTime(
      setYear,
      month,
      day,
      hour,
      minute,
      second,
      millisecond,
      microsecond,
    );
  }

  /// Returns the ordinal representation of the day of the month.
  ///
  /// For example, for the 1st day of the month, it returns "1st".
  /// For the 2nd day, it returns "2nd", and so on.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  String dayOfMonthOrdinal() => day.ordinal();
}

/// The date after [previous] carrying [start]'s wall-clock time, for
/// `generateDayList(isStartOfDay: false)`.
///
/// The day count is taken from [previous] but the time of day from [start], so a
/// gap-shifted time never propagates. Counting from [previous]'s date also means
/// a date the zone skipped entirely cannot appear twice.
DateTime _nextDayAtTimeOf(DateTime start, DateTime previous) {
  // Count whole calendar days in UTC, where every day is exactly 24 hours.
  final DateTime from = DateTime.utc(start.year, start.month, start.day);
  final DateTime to = DateTime.utc(previous.year, previous.month, previous.day);

  return start.addCalendarDays(to.difference(from).inDays + 1);
}
