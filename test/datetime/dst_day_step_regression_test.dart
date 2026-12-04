import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saropa_dart_utils/datetime/date_time_extensions.dart';
import 'package:saropa_dart_utils/datetime/date_time_range_utils.dart';
import 'package:saropa_dart_utils/datetime/period_split_utils.dart';

/// Regression tests for day stepping that used a fixed 24-hour [Duration].
///
/// The assertions hold in every zone; they only FAIL against the old code when
/// the process runs in a zone whose DST change falls on the pinned date. US
/// Eastern dates (Mar 8 / Nov 1, 2026) bite on a US machine; Europe/London dates
/// (Mar 29 / Oct 25, 2026, and Mar 31, 2024) bite under CI's TZ=Europe/London
/// step. In UTC they pass trivially.
void main() {
  group('nextDay / prevDay across DST', () {
    test('should land on the following calendar day after a 25-hour day', () {
      expect(DateTime(2026, 11, 1).nextDay(), DateTime(2026, 11, 2)); // US
      expect(DateTime(2026, 10, 25).nextDay(), DateTime(2026, 10, 26)); // EU
    });

    test('should not skip the 23-hour day when stepping back', () {
      expect(DateTime(2026, 3, 9).prevDay(), DateTime(2026, 3, 8)); // US
      expect(DateTime(2026, 3, 30).prevDay(), DateTime(2026, 3, 29)); // EU
    });

    // Behavior change: isStartOfDay: false now keeps the wall-clock time
    // (calendar day) instead of adding 24 elapsed hours.
    test('should keep the wall-clock time when isStartOfDay is false', () {
      expect(DateTime(2026, 10, 31, 12).nextDay(isStartOfDay: false), DateTime(2026, 11, 1, 12));
      expect(DateTime(2026, 3, 8, 12).prevDay(isStartOfDay: false), DateTime(2026, 3, 7, 12));
      expect(DateTime(2026, 10, 24, 12).nextDay(isStartOfDay: false), DateTime(2026, 10, 25, 12));
    });

    test('should keep a UTC value UTC when isStartOfDay is false', () {
      final DateTime next = DateTime.utc(2026, 3, 7, 12).nextDay(isStartOfDay: false);
      expect(next, DateTime.utc(2026, 3, 8, 12));
      expect(next.isUtc, isTrue);
    });
  });

  group('isDateAfterToday across DST', () {
    test('should treat late evening of a 25-hour day as today', () {
      final DateTime now = DateTime(2026, 11, 1, 9);
      expect(DateTime(2026, 11, 1, 23, 30).isDateAfterToday(now: now), isFalse); // US
      final DateTime euNow = DateTime(2026, 10, 25, 9);
      expect(DateTime(2026, 10, 25, 23, 30).isDateAfterToday(now: euNow), isFalse); // EU
    });

    test('should treat just past midnight after a 23-hour day as after today', () {
      final DateTime now = DateTime(2026, 3, 8, 9);
      expect(DateTime(2026, 3, 9, 0, 30).isDateAfterToday(now: now), isTrue); // US
      final DateTime euNow = DateTime(2026, 3, 29, 9);
      expect(DateTime(2026, 3, 30, 0, 30).isDateAfterToday(now: euNow), isTrue); // EU
    });

    test('should keep the ordinary boundaries', () {
      final DateTime now = DateTime(2026, 6, 15, 9);
      expect(DateTime(2026, 6, 15, 23, 59, 59).isDateAfterToday(now: now), isFalse);
      expect(DateTime(2026, 6, 16).isDateAfterToday(now: now), isTrue);
    });
  });

  group('isNthDayOfMonthInRange across DST', () {
    // Europe/London sprang forward on Sunday Mar 31, 2024, so the old
    // `DateTime(2024, 4).subtract(1 day)` month end was Mar 30 23:00 and the
    // whole month was skipped for a range starting Mar 31.
    test('should find a 5th Sunday that is the DST day ending the month', () {
      final DateTimeRange<DateTime> range = DateTimeRange(
        start: DateTime(2024, 3, 31),
        end: DateTime(2024, 4, 30),
      );
      expect(range.isNthDayOfMonthInRange(n: 5, dayOfWeek: DateTime.sunday, month: 3), isTrue);
    });
  });

  group('splitByMonth with UTC input', () {
    // Regression: boundaries were built with the local DateTime constructor,
    // mixing local month starts with the UTC end in one result.
    test('should return UTC boundaries for UTC input', () {
      final List<(DateTime, DateTime)> result = splitByMonth(
        DateTime.utc(2026, 1, 15),
        DateTime.utc(2026, 2, 10),
      );
      expect(result, <(DateTime, DateTime)>[
        (DateTime.utc(2026), DateTime.utc(2026, 1, 31)),
        (DateTime.utc(2026, 2), DateTime.utc(2026, 2, 10)),
      ]);
      expect(result.every(((DateTime, DateTime) s) => s.$1.isUtc && s.$2.isUtc), isTrue);
    });

    test('should keep local boundaries for local input', () {
      final List<(DateTime, DateTime)> result = splitByMonth(
        DateTime(2026, 3, 5),
        DateTime(2026, 3, 9),
      );
      expect(result.single.$1.isUtc, isFalse);
    });

    // Settled mixed-kind contract: start's kind wins and end is converted to
    // the same instant in that kind, so no segment mixes UTC and local.
    test('should convert a local end to UTC when start is UTC', () {
      final DateTime end = DateTime(2026, 2, 10, 12);
      final List<(DateTime, DateTime)> result = splitByMonth(DateTime.utc(2026, 1, 15), end);
      expect(result.every(((DateTime, DateTime) s) => s.$1.isUtc && s.$2.isUtc), isTrue);
      expect(result.last.$2, end.toUtc());
      expect(result.first.$1, DateTime.utc(2026));
    });

    test('should convert a UTC end to local when start is local', () {
      final DateTime end = DateTime.utc(2026, 2, 10, 12);
      final List<(DateTime, DateTime)> result = splitByMonth(DateTime(2026, 1, 15), end);
      expect(result.every(((DateTime, DateTime) s) => !s.$1.isUtc && !s.$2.isUtc), isTrue);
      expect(result.last.$2, end.toLocal());
      expect(result.last.$2.isAtSameMomentAs(end), isTrue);
    });

    // The month split follows the end INSTANT in start's calendar: a local end
    // late on Jan 31 lands in February UTC wherever the zone is west of UTC.
    test('should judge the end month in the start kind calendar', () {
      final DateTime end = DateTime(2026, 1, 31, 23);
      final List<(DateTime, DateTime)> result = splitByMonth(DateTime.utc(2026, 1, 15), end);
      expect(result.length, end.toUtc().month == 2 ? 2 : 1);
    });
  });

  group('nextDay / prevDay with UTC input', () {
    // Settled: the default isStartOfDay truncation keeps UTC input UTC (it
    // used to return LOCAL midnight of the UTC date, a different instant).
    test('should return UTC midnight for UTC input', () {
      final DateTime next = DateTime.utc(2026, 3, 7, 15).nextDay();
      expect(next, DateTime.utc(2026, 3, 8));
      expect(next.isUtc, isTrue);
      final DateTime prev = DateTime.utc(2026, 3, 8, 15).prevDay();
      expect(prev, DateTime.utc(2026, 3, 7));
      expect(prev.isUtc, isTrue);
    });

    test('should roll UTC input over month and year boundaries', () {
      expect(DateTime.utc(2025, 12, 31, 23).nextDay(), DateTime.utc(2026));
      expect(DateTime.utc(2024, 3, 1, 1).prevDay(), DateTime.utc(2024, 2, 29));
    });

    test('should keep local midnight for local input', () {
      final DateTime next = DateTime(2026, 3, 7, 15).nextDay();
      expect(next, DateTime(2026, 3, 8));
      expect(next.isUtc, isFalse);
    });

    test('should generate UTC day lists from UTC input', () {
      final List<DateTime> days = DateTime.utc(2026, 3, 7, 9).generateDayList(3);
      expect(days.skip(1).every((DateTime d) => d.isUtc), isTrue);
      expect(days.last, DateTime.utc(2026, 3, 9));
    });
  });

  // Regression: generateDayList(isStartOfDay: false) chained each day from the
  // previous result, so a time pushed forward by a spring-forward gap stayed
  // shifted on every later day. Each day now comes from the original start.
  group('generateDayList across a clock-change gap', () {
    test('should restore the wall-clock time after the gap day', () {
      // US: 02:30 does not exist on Mar 8, 2026.
      expect(DateTime(2026, 3, 7, 2, 30).generateDayList(4, isStartOfDay: false), <DateTime>[
        DateTime(2026, 3, 7, 2, 30),
        DateTime(2026, 3, 8, 2, 30), // constructor value: 03:30 where the gap exists
        DateTime(2026, 3, 9, 2, 30),
        DateTime(2026, 3, 10, 2, 30),
      ]);
      // EU: 01:30 does not exist on Mar 29, 2026.
      expect(DateTime(2026, 3, 28, 1, 30).generateDayList(3, isStartOfDay: false), <DateTime>[
        DateTime(2026, 3, 28, 1, 30),
        DateTime(2026, 3, 29, 1, 30),
        DateTime(2026, 3, 30, 1, 30),
      ]);
    });

    test('should keep a UTC list UTC at the same time of day', () {
      final List<DateTime> days = DateTime.utc(2026, 3, 7, 2, 30).generateDayList(
        3,
        isStartOfDay: false,
      );
      expect(days.last, DateTime.utc(2026, 3, 9, 2, 30));
      expect(days.every((DateTime d) => d.isUtc), isTrue);
    });
  });
}
