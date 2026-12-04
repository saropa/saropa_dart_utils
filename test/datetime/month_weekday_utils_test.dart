import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/datetime/month_weekday_utils.dart';

void main() {
  group('MonthWeekdayUtils.nthWeekdayOfMonth', () {
    test('returns the 2nd Sunday of March 2026 (US DST start)', () {
      expect(
        MonthWeekdayUtils.nthWeekdayOfMonth(2026, 3, 2, DateTime.sunday),
        DateTime(2026, 3, 8),
      );
    });

    test('returns the 1st Monday of June 2026', () {
      expect(
        MonthWeekdayUtils.nthWeekdayOfMonth(2026, 6, 1, DateTime.monday),
        DateTime(2026, 6),
      );
    });

    test('returns the 5th Friday of January 2026 (exists)', () {
      expect(
        MonthWeekdayUtils.nthWeekdayOfMonth(2026, 1, 5, DateTime.friday),
        DateTime(2026, 1, 30),
      );
    });

    test('returns null for a 5th Friday of February 2026 (does not exist)', () {
      expect(
        MonthWeekdayUtils.nthWeekdayOfMonth(2026, 2, 5, DateTime.friday),
        isNull,
      );
    });

    test('returns null for n < 1', () {
      expect(MonthWeekdayUtils.nthWeekdayOfMonth(2026, 3, 0, DateTime.sunday), isNull);
    });

    test('returns null for an out-of-range month', () {
      expect(MonthWeekdayUtils.nthWeekdayOfMonth(2026, 13, 1, DateTime.sunday), isNull);
      expect(MonthWeekdayUtils.nthWeekdayOfMonth(2026, 0, 1, DateTime.sunday), isNull);
    });

    test('returns null for an out-of-range weekday', () {
      expect(MonthWeekdayUtils.nthWeekdayOfMonth(2026, 3, 1, 8), isNull);
      expect(MonthWeekdayUtils.nthWeekdayOfMonth(2026, 3, 1, 0), isNull);
    });
  });

  group('MonthWeekdayUtils.lastWeekdayOfMonth', () {
    test('returns the last Sunday of October 2026 (EU DST end)', () {
      expect(
        MonthWeekdayUtils.lastWeekdayOfMonth(2026, 10, DateTime.sunday),
        DateTime(2026, 10, 25),
      );
    });

    test('returns the last Sunday of March 2026 (EU DST start)', () {
      expect(
        MonthWeekdayUtils.lastWeekdayOfMonth(2026, 3, DateTime.sunday),
        DateTime(2026, 3, 29),
      );
    });

    test('handles a 28-day February (last Monday Feb 2026)', () {
      expect(
        MonthWeekdayUtils.lastWeekdayOfMonth(2026, 2, DateTime.monday),
        DateTime(2026, 2, 23),
      );
    });

    test('handles a leap-year February (last Friday Feb 2024)', () {
      expect(
        MonthWeekdayUtils.lastWeekdayOfMonth(2024, 2, DateTime.friday),
        DateTime(2024, 2, 23),
      );
    });

    // Regression: stepping back with fixed 24h Durations crossed a DST change
    // in zones that switch late in a month, yielding 01:00 or the previous day.
    // The sweep covers pre-2007 US and current EU late-month transitions; it
    // only exercises the bug when the host zone observes such a transition.
    test('returns local midnight on the right weekday across DST changes', () {
      for (int year = 1990; year <= 2035; year++) {
        for (int month = DateTime.january; month <= DateTime.december; month++) {
          for (int weekday = DateTime.monday; weekday <= DateTime.sunday; weekday++) {
            final DateTime result = MonthWeekdayUtils.lastWeekdayOfMonth(year, month, weekday);
            final DateTime midnight = DateTime(result.year, result.month, result.day);

            expect(result, midnight);
            expect(result.weekday, weekday);
            expect(result.month, month);
            // Last occurrence: one week later falls outside the month.
            expect(DateTime(year, month, result.day + 7).month, isNot(month));
          }
        }
      }
    });

    // Pinned case for US zones before 2007 (fall-back on October's last Sunday,
    // 2005-10-30). Before the fix: 2005-10-29 01:00. After: 2005-10-29 00:00.
    // A host without that transition (UTC) gets 00:00 from either version.
    test('returns midnight for a step back across the October 2005 change', () {
      expect(
        MonthWeekdayUtils.lastWeekdayOfMonth(2005, DateTime.october, DateTime.saturday),
        DateTime(2005, 10, 29),
      );
    });

    // Pinned case for EU zones (spring-forward on 2025-03-30, with the month
    // ending Monday the 31st). Before the fix: 2025-03-28 23:00, the wrong date.
    // After: 2025-03-29 00:00. Only a host on EU rules can tell them apart.
    test('returns the right date for a step back across the March 2025 change', () {
      expect(
        MonthWeekdayUtils.lastWeekdayOfMonth(2025, DateTime.march, DateTime.saturday),
        DateTime(2025, 3, 29),
      );
    });

    test('handles December (next-month rollover) (last Thursday Dec 2026)', () {
      expect(
        MonthWeekdayUtils.lastWeekdayOfMonth(2026, 12, DateTime.thursday),
        DateTime(2026, 12, 31),
      );
    });
  });
}
