import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show DateTimeRange;
import 'package:saropa_dart_utils/datetime/business_calendar_utils.dart';
import 'package:saropa_dart_utils/datetime/calendar_heatmap_utils.dart';
// Prefixed: the weekend-only free functions share names with BusinessCalendar.
import 'package:saropa_dart_utils/datetime/date_time_business_days_utils.dart' as weekdays;
import 'package:saropa_dart_utils/datetime/date_time_calendar_day_extensions.dart';
import 'package:saropa_dart_utils/datetime/date_time_extensions.dart';
import 'package:saropa_dart_utils/datetime/date_time_range_utils.dart';
import 'package:saropa_dart_utils/datetime/date_time_relative_predicate_extensions.dart';
import 'package:saropa_dart_utils/datetime/month_weekday_utils.dart';
import 'package:saropa_dart_utils/datetime/period_split_utils.dart';
import 'package:saropa_dart_utils/datetime/quiet_hours_utils.dart';
import 'package:saropa_dart_utils/datetime/relative_date_bucket_utils.dart';
import 'package:saropa_dart_utils/datetime/sla_calculator_utils.dart';

/// Tests for zones whose clock change SKIPS local midnight (00:00 -> 01:00).
///
/// Every assertion holds in every zone, but they only BITE when the process runs
/// in one of the zones named below; anywhere else (including US Eastern,
/// Europe/London and UTC) the pinned day has an ordinary midnight and the tests
/// pass trivially. The Dart VM on Windows ignores `TZ`, so run on Linux or
/// macOS, e.g. `TZ=America/Havana flutter test <this file>`.
void main() {
  // Zone name -> a date whose local midnight that zone skipped.
  final Map<String, (int, int, int)> skippedDays = <String, (int, int, int)>{
    'America/Havana': (2026, 3, 8),
    'America/Santiago': (2026, 9, 6),
    'America/Asuncion': (2023, 10, 1),
    'Asia/Beirut': (2024, 3, 31),
  };

  for (final MapEntry<String, (int, int, int)> entry in skippedDays.entries) {
    final (int y, int m, int d) = entry.value;

    group('around the skipped midnight of ${entry.key} ($y-$m-$d)', () {
      // Expected values go through the same constructor as the library, so the
      // skipped day's "midnight" is 01:00 exactly where the zone skips it.
      final DateTime before = DateTime(y, m, d - 1);
      final DateTime skipped = DateTime(y, m, d);
      final DateTime after = DateTime(y, m, d + 1);

      test('should truncate to the same calendar date', () {
        final DateTime start = DateTime(y, m, d, 12).startOfDayInKind;
        expect(start, skipped);
        expect(start.day, d);
        expect(start.hour, lessThanOrEqualTo(1));
      });

      test('should return a real midnight after stepping off the skipped day', () {
        expect(skipped.nextDay(), after);
        expect(skipped.prevDay(), before);
        expect(skipped.addCalendarDays(1).startOfDayInKind, after);
      });

      test('should step onto the skipped day from either side', () {
        expect(before.nextDay(), skipped);
        expect(after.prevDay(), skipped);
      });

      test('should not carry the skipped hour through a day list', () {
        expect(before.generateDayList(4), <DateTime>[
          before,
          skipped,
          after,
          DateTime(y, m, d + 2),
        ]);
        expect(DateTime(y, m, d - 1, 0, 30).generateDayList(3, isStartOfDay: false), <DateTime>[
          DateTime(y, m, d - 1, 0, 30),
          DateTime(y, m, d, 0, 30),
          DateTime(y, m, d + 1, 0, 30),
        ]);
      });

      test('should end today at the next real midnight in isDateAfterToday', () {
        final DateTime now = DateTime(y, m, d, 12);
        expect(DateTime(y, m, d, 23, 30).isDateAfterToday(now: now), isFalse);
        expect(DateTime(y, m, d + 1, 0, 30).isDateAfterToday(now: now), isTrue);
      });

      test('should keep the older-than boundaries on the calendar day', () {
        final DateTime now = DateTime(y, m, d + 1, 12);
        expect(DateTime(y, m, d - 1, 23, 30).isOlderThanYesterday(now: now), isTrue);
        expect(DateTime(y, m, d, 1, 30).isOlderThanYesterday(now: now), isFalse);
        expect(DateTime(y, m, d - 1, 23, 30).isOlderThanToday(now: skipped), isTrue);
      });

      test('should count one day across the skipped midnight', () {
        expect(relativeDateBucket(skipped, after), 'yesterday');
        expect(relativeDateBucket(before, skipped), 'yesterday');
      });

      test('should return midnight business days after the skipped day', () {
        // No weekend days, so the weekday of each pinned date cannot matter.
        final BusinessCalendar calendar = BusinessCalendar(weekendDays: <int>{});
        expect(calendar.addBusinessDays(skipped, 1), after);
        expect(calendar.addBusinessDays(before, 2), after);
      });

      test('should key heatmap counts on the skipped day', () {
        final Map<DateTime, int> daily = dailyCounts(<DateTime>[DateTime(y, m, d, 12)]);
        final List<List<int>> grid = heatmapGrid(daily, before, after);
        expect(
          grid.expand((List<int> week) => week).where((int count) => count == 1),
          hasLength(1),
        );
      });

      test('should end quiet hours at the right wall time', () {
        // 22:00-07:00 wraps midnight.
        final QuietHours quiet = QuietHours.daily(1320, 420);
        expect(quiet.quietUntil(DateTime(y, m, d - 1, 23)), DateTime(y, m, d, 7));
        expect(quiet.quietUntil(DateTime(y, m, d, 23)), DateTime(y, m, d + 1, 7));
      });

      test('should find SLA windows on the days around the skipped midnight', () {
        // 09:00-10:00 every day: two hours of work span two calendar days.
        final SlaCalculator sla = SlaCalculator(
          BusinessHours.uniform(
            openMinute: 540,
            closeMinute: 600,
            days: <int>{1, 2, 3, 4, 5, 6, 7},
          ),
        );
        expect(
          sla.addWorkingTime(DateTime(y, m, d, 9), const Duration(hours: 2)),
          DateTime(y, m, d + 1, 10),
        );
        expect(
          sla.workingTimeBetween(skipped, DateTime(y, m, d + 1, 12)),
          const Duration(hours: 2),
        );
      });
    });
  }

  // Pacific/Apia (Samoa) skipped the whole of Dec 30, 2011. Bites only there.
  group('around a skipped calendar date (Pacific/Apia)', () {
    test('should move to an earlier date in prevDay', () {
      final DateTime start = DateTime(2011, 12, 31);
      expect(start.prevDay().isBefore(start), isTrue);
      expect(start.prevDay(isStartOfDay: false).isBefore(start), isTrue);
    });

    // These bite only in Pacific/Apia, where the old backward step rebuilt Dec
    // 31 forever (a synchronous loop, so a regression hangs instead of failing).
    test('should pass the skipped date in previousBusinessDay', () {
      final DateTime start = DateTime(2011, 12, 31);
      // Default Sat/Sun weekend: Dec 31, 2011 is a Saturday.
      expect(BusinessCalendar().previousBusinessDay(start).isBefore(start), isTrue);
      // No weekend: every step must still reach an earlier date.
      final BusinessCalendar everyDay = BusinessCalendar(weekendDays: <int>{});
      expect(everyDay.previousBusinessDay(start).isBefore(start), isTrue);
    });

    test('should pass the skipped date when subtracting business days', () {
      final DateTime start = DateTime(2011, 12, 31);
      final BusinessCalendar everyDay = BusinessCalendar(weekendDays: <int>{});
      // Two steps back must be two distinct dates before the start.
      final DateTime two = everyDay.addBusinessDays(start, -2);
      expect(two.isBefore(everyDay.addBusinessDays(start, -1)), isTrue);
      expect(weekdays.addBusinessDays(start, -1).isBefore(start), isTrue);
    });

    test('should move forward off the day before the skipped date', () {
      final DateTime start = DateTime(2011, 12, 29);
      expect(BusinessCalendar().nextBusinessDay(start).isAfter(start), isTrue);
      expect(weekdays.addBusinessDays(start, 1).isAfter(start), isTrue);
    });

    test('should not repeat a date in a day list that keeps the time', () {
      final List<DateTime> days = DateTime(
        2011,
        12,
        29,
        12,
      ).generateDayList(4, isStartOfDay: false);
      expect(days.map((DateTime d) => (d.month, d.day)).toSet(), hasLength(4));
    });
  });

  group('month boundaries next to a skipped midnight', () {
    // America/Asuncion skipped midnight on Oct 1, 2023, the 1st of a month.
    test('should end the previous month at midnight in splitByMonth', () {
      final List<(DateTime, DateTime)> result = splitByMonth(
        DateTime(2023, 9),
        DateTime(2023, 10, 15),
      );
      expect(result.first.$2, DateTime(2023, 9, 30));
      expect(result.last, (DateTime(2023, 10), DateTime(2023, 10, 15)));
    });

    // Asia/Beirut skipped midnight on Sunday Mar 31, 2024, the last of a month.
    test('should return midnight when stepping back from a skipped month end', () {
      expect(
        MonthWeekdayUtils.lastWeekdayOfMonth(2024, 3, DateTime.saturday),
        DateTime(2024, 3, 30),
      );
      expect(
        MonthWeekdayUtils.lastWeekdayOfMonth(2024, 3, DateTime.sunday),
        DateTime(2024, 3, 31),
      );
    });

    test('should find a 5th Sunday on a skipped month end', () {
      final DateTimeRange<DateTime> range = DateTimeRange<DateTime>(
        start: DateTime(2024, 3, 31),
        end: DateTime(2024, 4, 30),
      );
      expect(range.isNthDayOfMonthInRange(n: 5, dayOfWeek: DateTime.sunday, month: 3), isTrue);
    });
  });
}
