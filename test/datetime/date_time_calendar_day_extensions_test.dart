import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/datetime/date_time_calendar_day_extensions.dart';

/// DST-pinned cases bite only when the process runs in a zone whose change
/// falls on that date (US Eastern locally, Europe/London in CI); the expected
/// values hold in every zone.
void main() {
  group('startOfDayInKind', () {
    test('should drop the time of day of a local value and stay local', () {
      final DateTime result = DateTime(2026, 3, 7, 15, 30, 45, 1, 2).startOfDayInKind;
      expect(result, DateTime(2026, 3, 7));
      expect(result.isUtc, isFalse);
    });

    // The difference from startOfDay / toDateOnly(), which return local.
    test('should keep a UTC value UTC on its UTC calendar date', () {
      final DateTime result = DateTime.utc(2026, 3, 7, 23, 59, 59, 999, 999).startOfDayInKind;
      expect(result, DateTime.utc(2026, 3, 7));
      expect(result.isUtc, isTrue);
    });

    test('should return an equal value for an existing midnight', () {
      expect(DateTime.utc(2024, 2, 29).startOfDayInKind, DateTime.utc(2024, 2, 29));
      expect(DateTime(2024, 12, 31).startOfDayInKind, DateTime(2024, 12, 31));
    });

    // US Mar 8 / Nov 1 and EU Mar 29 / Oct 25, 2026 are clock-change days.
    test('should return midnight from late on a clock-change day', () {
      expect(DateTime(2026, 3, 8, 23, 30).startOfDayInKind, DateTime(2026, 3, 8));
      expect(DateTime(2026, 11, 1, 23, 30).startOfDayInKind, DateTime(2026, 11, 1));
      expect(DateTime(2026, 3, 29, 23, 30).startOfDayInKind, DateTime(2026, 3, 29));
      expect(DateTime(2026, 10, 25, 23, 30).startOfDayInKind, DateTime(2026, 10, 25));
    });
  });

  group('DateTimeCalendarDayExtensions', () {
    group('addCalendarDays', () {
      test('should return the same value for zero days', () {
        final DateTime d = DateTime(2026, 5, 4, 7, 8);
        expect(identical(d.addCalendarDays(0), d), isTrue);
      });

      test('should keep local midnight across a fall-back (25-hour) day', () {
        expect(DateTime(2026, 11, 1).addCalendarDays(1), DateTime(2026, 11, 2)); // US
        expect(DateTime(2026, 10, 25).addCalendarDays(1), DateTime(2026, 10, 26)); // EU
      });

      test('should keep local midnight across a spring-forward (23-hour) day', () {
        expect(DateTime(2026, 3, 8).addCalendarDays(1), DateTime(2026, 3, 9)); // US
        expect(DateTime(2026, 3, 29).addCalendarDays(1), DateTime(2026, 3, 30)); // EU
        expect(DateTime(2026, 3, 9).addCalendarDays(-1), DateTime(2026, 3, 8)); // US
      });

      test('should keep the wall-clock time of day across DST', () {
        final DateTime r = DateTime(2026, 10, 31, 12, 34, 56, 789, 10).addCalendarDays(1);
        expect(r, DateTime(2026, 11, 1, 12, 34, 56, 789, 10));
        expect(DateTime(2026, 3, 1, 9).addCalendarDays(30), DateTime(2026, 3, 31, 9));
      });

      test('should roll over month and year boundaries', () {
        expect(DateTime(2026, 1, 31).addCalendarDays(1), DateTime(2026, 2));
        expect(DateTime(2026, 12, 31, 18).addCalendarDays(1), DateTime(2027, 1, 1, 18));
        expect(DateTime(2026).addCalendarDays(-1), DateTime(2025, 12, 31));
        expect(DateTime(2026).addCalendarDays(365), DateTime(2027));
      });

      test('should handle leap days', () {
        expect(DateTime(2024, 2, 28).addCalendarDays(1), DateTime(2024, 2, 29));
        expect(DateTime(2023, 2, 28).addCalendarDays(1), DateTime(2023, 3));
        expect(DateTime(2024, 3).addCalendarDays(-1), DateTime(2024, 2, 29));
        expect(DateTime(2024).addCalendarDays(366), DateTime(2025));
      });

      test('should preserve UTC and equal adding 24-hour multiples there', () {
        final DateTime start = DateTime.utc(2026, 3, 7, 12);
        final DateTime r = start.addCalendarDays(2);
        expect(r.isUtc, isTrue);
        expect(r, DateTime.utc(2026, 3, 9, 12));
        expect(r, start.add(const Duration(days: 2)));
      });

      test('should keep local values local', () {
        expect(DateTime(2026, 6, 1).addCalendarDays(3).isUtc, isFalse);
      });

      // Settled contract: a wall time inside a spring-forward gap resolves
      // exactly as the DateTime constructor resolves those fields (forward by
      // the gap on the Dart VM). The forward check runs only when the current
      // zone actually has the gap on that date, so it holds in every zone.
      test('should resolve a nonexistent spring-forward time like the constructor', () {
        _expectGapResolvedForward(DateTime(2026, 3, 7, 2, 30), DateTime(2026, 3, 8, 2, 30)); // US
        _expectGapResolvedForward(DateTime(2026, 3, 28, 1, 30), DateTime(2026, 3, 29, 1, 30)); // EU
      });

      test('should move backward for negative days', () {
        expect(DateTime(2026, 3, 1, 6).addCalendarDays(-1), DateTime(2026, 2, 28, 6));
        expect(DateTime.utc(2026, 1, 3).addCalendarDays(-10), DateTime.utc(2025, 12, 24));
      });
    });
  });
}

/// Asserts [start] + 1 calendar day equals the constructor's [requested] value
/// and, when [requested]'s wall time is skipped in this zone, that it moved
/// forward one hour on the same date instead of backward to the prior day.
void _expectGapResolvedForward(DateTime start, DateTime requested) {
  final DateTime result = start.addCalendarDays(1);
  expect(result, requested);
  expect(result.day, start.day + 1);
  // A gap shows up as the constructor not keeping the requested hour.
  if (requested.hour != start.hour) {
    expect(result.hour, start.hour + 1);
    expect(result.minute, start.minute);
  }
}
