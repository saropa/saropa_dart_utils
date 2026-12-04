/// DST-safe calendar-day arithmetic and same-kind date truncation on
/// [DateTime].
///
/// `DateTime.add(Duration(days: n))` adds n * 24 elapsed hours. On a LOCAL
/// DateTime whose span crosses a daylight-saving change, that lands an hour off
/// the original wall-clock time — and from midnight it can land on 23:00 of the
/// previous calendar day. The existing `addDays` (Jiffy-based) shows the same
/// drift, so this extension shifts the calendar fields instead.
library;

import 'package:meta/meta.dart';

/// Calendar-field (not elapsed-time) day arithmetic on [DateTime].
extension DateTimeCalendarDayExtensions on DateTime {
  /// Midnight starting this value's calendar day, keeping its kind: a UTC value
  /// gives UTC midnight, a local value gives local midnight.
  ///
  /// Differs from `startOfDay` and `toDateOnly()`, which always return a LOCAL
  /// value, so for a UTC receiver they name a different instant.
  ///
  /// Where a zone's clock change skips local midnight, the result is whatever
  /// `DateTime(year, month, day)` gives for that date; on the Dart VM a skipped
  /// wall time is pushed forward (00:00 becomes 01:00).
  ///
  /// Example:
  /// ```dart
  /// DateTime.utc(2026, 3, 7, 15, 30).startOfDayInKind; // 2026-03-07 00:00Z
  /// DateTime(2026, 3, 7, 15, 30).startOfDayInKind; // 2026-03-07 00:00 (local)
  /// ```
  @useResult
  DateTime get startOfDayInKind {
    // Branch on the kind: a plain DateTime(...) would turn a UTC value local.
    if (isUtc) {
      return DateTime.utc(year, month, day);
    }
    return DateTime(year, month, day);
  }

  /// Returns this date moved by [days] calendar days, keeping the wall-clock
  /// time of day and the UTC/local kind of this [DateTime].
  ///
  /// Negative [days] move backward. Month, year, and leap-day boundaries roll
  /// over through [DateTime]'s own field normalization (day 0 is the previous
  /// month's last day; day 32 of January is February 1).
  ///
  /// Unlike `add(Duration(days: n))`, a local midnight stays at local midnight
  /// across a DST change. UTC values have no DST, so for them this equals
  /// adding n * 24h.
  ///
  /// Nonexistent wall times: if the kept time falls inside a spring-forward gap
  /// on the target day, the result is exactly what `DateTime(y, m, d, h, ...)`
  /// gives for those fields: no extra adjustment is made. On the Dart VM that
  /// is the time pushed forward by the gap length, so 02:30 on the US Eastern
  /// spring-forward day becomes 03:30 the same day (verified on Windows; tests
  /// pin it for whichever zone the suite runs in). A repeated fall-back time
  /// resolves to whichever of its two instants the platform picks.
  ///
  /// Stepping FROM a value that was itself pushed forward (such as 01:00 on a
  /// day whose midnight is skipped) keeps the pushed time; apply
  /// [startOfDayInKind] to the result when a midnight is required.
  ///
  /// Example:
  /// ```dart
  /// // US Eastern: Nov 1, 2026 is a 25-hour day.
  /// DateTime(2026, 11, 1).addCalendarDays(1); // 2026-11-02 00:00 (local)
  /// DateTime(2026, 11, 1).add(const Duration(days: 1)); // 2026-11-01 23:00
  /// DateTime.utc(2024, 2, 28, 9).addCalendarDays(1); // 2024-02-29 09:00Z
  /// DateTime(2024, 1, 1).addCalendarDays(-1); // 2023-12-31 00:00
  /// // US Eastern: 02:30 does not exist on Mar 8, 2026.
  /// DateTime(2026, 3, 7, 2, 30).addCalendarDays(1); // 2026-03-08 03:30
  /// ```
  @useResult
  DateTime addCalendarDays(int days) {
    // Zero is the identity; return this to avoid rebuilding an equal value.
    if (days == 0) {
      return this;
    }
    // Rebuild from calendar fields in the same kind (UTC vs local) as this
    // value: a plain DateTime(...) would silently turn a UTC input into local.
    if (isUtc) {
      // A day outside 1..31 intentionally rolls into the adjacent month or year.
      return DateTime.utc(year, month, day + days, hour, minute, second, millisecond, microsecond);
    }
    return DateTime(year, month, day + days, hour, minute, second, millisecond, microsecond);
  }
}
