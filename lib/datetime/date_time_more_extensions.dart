import 'package:meta/meta.dart';

/// DateTime More: is same day, is morning/afternoon/evening, duration between, within last N, etc. Roadmap #304-310.
extension DateTimeMoreExtensions on DateTime {
  /// True if this date is the same calendar day as [other].
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isSameDay(DateTime other) => year == other.year && month == other.month && day == other.day;

  /// True if hour is in 5..11 (morning).
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get isMorning => hour >= 5 && hour < 12;

  /// True if hour is in 12..16 (afternoon).
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get isAfternoon => hour >= 12 && hour < 17;

  /// True if hour is >= 17 or < 5 (evening/night).
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get isEvening => hour >= 17 || hour < 5;

  /// True if this is on or after [now] minus [n] days and not after [now].
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isWithinLastDays(int n, DateTime now) {
    // Local midnight n calendar days back. Calendar arithmetic is used instead of
    // subtracting a Duration so that DST transitions do not shift the cutoff.
    // ignore: saropa_lints/avoid_datetime_constructor -- steps back n calendar days from a valid DateTime; underflow into earlier months is intended (DST-safe, unlike Duration)
    final DateTime cutoff = DateTime(now.year, now.month, now.day - n);
    return !isBefore(cutoff) && !isAfter(now);
  }

  /// True if this is within the last [n] hours before [now].
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isWithinLastHours(int n, DateTime now) {
    final DateTime cutoff = now.subtract(Duration(hours: n));
    return !isBefore(cutoff) && !isAfter(now);
  }
}

/// Returns the absolute [Duration] between [a] and [b], regardless of order.
///
/// Example:
/// ```dart
/// durationBetween(DateTime(2020), DateTime(2020, 1, 2)); // 1 day
/// ```
/// Audited: 2026-06-12 11:26 EDT
Duration durationBetween(DateTime a, DateTime b) => b.difference(a).abs();

/// Returns the first day of each month from [start] through [end] inclusive.
/// The day and time components of the inputs are ignored.
///
/// Example:
/// ```dart
/// monthsBetween(DateTime(2020, 1, 15), DateTime(2020, 3, 1));
/// // [2020-01-01, 2020-02-01, 2020-03-01]
/// ```
/// Audited: 2026-06-12 11:26 EDT
List<DateTime> monthsBetween(DateTime start, DateTime end) {
  final List<DateTime> out = <DateTime>[];
  // Both bounds are truncated to the first of the month (local time) so that the
  // inputs' day and time components cannot affect the loop comparison.
  // ignore: saropa_lints/avoid_datetime_constructor -- year/month from a valid DateTime; the omitted day defaults to 1, which exists in every month
  DateTime d = DateTime(start.year, start.month);
  // ignore: saropa_lints/avoid_datetime_constructor -- year/month from a valid DateTime; the omitted day defaults to 1, which exists in every month
  final DateTime e = DateTime(end.year, end.month);
  while (!d.isAfter(e)) {
    out.add(d);
    // Step one calendar month; month 13 rolls over to January of the next year.
    // ignore: saropa_lints/avoid_datetime_constructor, saropa_lints/avoid_datetime_constructor_unvalidated -- month + 1 with the day omitted is always the 1st of the next month; December rolling to January is intended
    d = DateTime(d.year, d.month + 1);
  }
  return out;
}

/// List of years from [start].year through [end].year (inclusive).
/// Audited: 2026-06-12 11:26 EDT
List<int> yearsBetween(DateTime start, DateTime end) {
  final List<int> out = <int>[];
  for (int y = start.year; y <= end.year; y++) {
    out.add(y);
  }
  return out;
}
