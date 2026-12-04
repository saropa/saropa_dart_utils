part of 'date_time_relative_predicate_extensions.dart';

/// Calendar-day predicates and a descriptive relative-time formatter on
/// [DateTime].
///
/// The four predicates ([isTomorrow], [isYesterday], [isOlderThanToday],
/// [isOlderThanYesterday]) and [relativeTime] each accept an optional `now`
/// reference (defaulting to [DateTime.now]) so callers can pin a deterministic
/// clock in tests instead of mutating global time.
///
/// Note the two predicate families treat time zones differently and this is
/// intentional: [isTomorrow] / [isYesterday] compare on calendar fields via
/// [DateTimeComparisonExtensions.isSameDateOnly] (so a UTC receiver and a local
/// `now` are compared by their displayed year/month/day, ignoring the offset),
/// while [isOlderThanToday] / [isOlderThanYesterday] use the instant comparison
/// [DateTime.isBefore] (which is offset-aware). Mixing UTC and local across the
/// two families therefore yields different answers — pass a `now` in the same
/// zone as the receiver to keep results unambiguous.
extension RelativeTimeUtils on DateTime {
  /// Returns `true` if this [DateTime] is the calendar day after [now].
  ///
  /// Compares date-only (year/month/day), so the time component is irrelevant:
  /// `23:59` on the next day still counts as tomorrow. Pass [now] to pin the
  /// clock for deterministic tests.
  ///
  /// DST-safe: tomorrow is found by stepping [now]'s calendar fields, not by
  /// adding 24 elapsed hours, so a 23-hour or 25-hour local day cannot shift
  /// the answer onto the wrong calendar day.
  ///
  /// Example:
  /// ```dart
  /// final now = DateTime(2024, 6, 15);
  /// DateTime(2024, 6, 16).isTomorrow(now: now); // true
  /// DateTime(2024, 6, 15).isTomorrow(now: now); // false
  /// // US Eastern: Nov 1, 2026 is a 25-hour day.
  /// DateTime(2026, 11, 2).isTomorrow(now: DateTime(2026, 11, 1)); // true
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isTomorrow({DateTime? now}) {
    // Bug fix: `now.add(Duration(days: 1))` landed on 23:00 the SAME day from
    // midnight of a 25-hour day (and skipped the 23-hour day from late evening).
    final DateTime tomorrow = _shiftCalendarDay(now ?? DateTime.now(), 1);

    return isSameDateOnly(tomorrow);
  }

  /// Returns `true` if this [DateTime] is the calendar day before [now].
  ///
  /// Compares date-only (year/month/day), so the time component is irrelevant:
  /// `00:01` on the prior day still counts as yesterday. Pass [now] to pin the
  /// clock for deterministic tests.
  ///
  /// DST-safe (see [isTomorrow]): yesterday is found by stepping calendar
  /// fields, so a 23-hour or 25-hour local day cannot shift the answer.
  ///
  /// Example:
  /// ```dart
  /// final now = DateTime(2024, 3, 1);
  /// DateTime(2024, 2, 29).isYesterday(now: now); // true (leap day)
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isYesterday({DateTime? now}) {
    // Bug fix: `now.subtract(Duration(days: 1))` skipped the 23-hour day just
    // after midnight and stayed on the same day late on a 25-hour day.
    final DateTime yesterday = _shiftCalendarDay(now ?? DateTime.now(), -1);

    return isSameDateOnly(yesterday);
  }

  /// Returns `true` if this [DateTime] is strictly before the start of today
  /// (midnight at the beginning of [now]'s calendar day).
  ///
  /// The boundary is exclusive: the exact start-of-today instant
  /// (`00:00:00.000`) returns `false`; one microsecond earlier returns `true`.
  /// Any time later in today also returns `false`. Pass [now] to pin the clock.
  /// The boundary is midnight in [now]'s kind: UTC midnight for a UTC [now].
  ///
  /// Uses the offset-aware [DateTime.isBefore] (instant comparison), unlike the
  /// field-based [isYesterday] / [isTomorrow] — see the extension-level note on
  /// mixing UTC and local receivers.
  ///
  /// Example:
  /// ```dart
  /// final now = DateTime(2024, 6, 15, 12);
  /// DateTime(2024, 6, 14).isOlderThanToday(now: now);        // true
  /// DateTime(2024, 6, 15, 8).isOlderThanToday(now: now);     // false
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isOlderThanToday({DateTime? now}) {
    final DateTime resolvedNow = now ?? DateTime.now();

    // Midnight at the start of now's day; any instant before it is "older than
    // today". Building the boundary from fields drops the time-of-day of now.
    // Bug fix: built in now's kind; a UTC now used to get a LOCAL midnight.
    final DateTime startOfToday = _midnightInKindOf(resolvedNow, 0);

    return isBefore(startOfToday);
  }

  /// Returns `true` if this [DateTime] is strictly before the start of
  /// yesterday (midnight at the beginning of the day before [now]).
  ///
  /// The boundary is exclusive: the exact start-of-yesterday instant returns
  /// `false` (it is yesterday, not older than yesterday); the entirety of
  /// yesterday and today also return `false`. Pass [now] to pin the clock.
  ///
  /// DST-safe: the boundary is yesterday's midnight built from calendar fields
  /// in [now]'s kind (UTC midnight for a UTC [now], else local), so it is
  /// correct even when yesterday was 23 or 25 hours long.
  ///
  /// Uses the offset-aware [DateTime.isBefore] (instant comparison) — see the
  /// extension-level note on mixing UTC and local receivers.
  ///
  /// Example:
  /// ```dart
  /// final now = DateTime(2024, 6, 15, 12);
  /// DateTime(2024, 6, 13).isOlderThanYesterday(now: now); // true
  /// DateTime(2024, 6, 14).isOlderThanYesterday(now: now); // false (yesterday)
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool isOlderThanYesterday({DateTime? now}) {
    final DateTime resolvedNow = now ?? DateTime.now();

    // Bug fix: this was `startOfToday.subtract(Duration(days: 1))`, which the old
    // comment wrongly called DST-safe. When yesterday was 25 hours long the
    // boundary landed on 01:00 yesterday (00:30 yesterday counted as older);
    // when it was 23 hours long it landed on 23:00 two days back. Building
    // yesterday's midnight from calendar fields gives the true boundary.
    final DateTime startOfYesterday = _midnightInKindOf(resolvedNow, -1);

    return isBefore(startOfYesterday);
  }
}

/// Midnight starting the calendar day [dayOffset] days from [now]'s day, in
/// [now]'s kind (UTC or local).
///
/// Bug fix: the boundaries of isOlderThanToday / isOlderThanYesterday were
/// always LOCAL, so a UTC `now` got local midnight of its UTC date, an instant
/// off by the local offset. Built from calendar fields (not a Duration) so a
/// 23-hour or 25-hour local day cannot move the boundary.
DateTime _midnightInKindOf(DateTime now, int dayOffset) {
  if (now.isUtc) {
    // A day outside the month intentionally rolls into the adjacent month.
    return DateTime.utc(now.year, now.month, now.day + dayOffset);
  }
  return DateTime(now.year, now.month, now.day + dayOffset);
}

/// [d]'s calendar date moved by [days], as a UTC midnight value.
///
/// Only the year/month/day fields of the result are meaningful: callers compare
/// it with [DateTimeComparisonExtensions.isSameDateOnly]. UTC is used because it
/// has no DST, so neither a 23/25-hour day nor a nonexistent local midnight can
/// move the date, whatever zone [d] is in.
DateTime _shiftCalendarDay(DateTime d, int days) =>
    // A day outside 1..31 intentionally rolls into the adjacent month or year.
    DateTime.utc(d.year, d.month, d.day + days);
