import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/datetime/date_time_relative_predicate_extensions.dart';

/// Regression tests for isTomorrow / isYesterday / isOlderThanYesterday, which
/// stepped a fixed 24-hour [Duration] from `now` (or from start of today).
///
/// The expected values hold in every zone; they only FAIL against the old code
/// when the process runs in a zone whose DST change falls on the pinned date:
/// US Eastern (Mar 8 / Nov 1, 2026) on a US machine, Europe/London (Mar 29 /
/// Oct 25, 2026) under CI's TZ=Europe/London job. In UTC they pass trivially.
void main() {
  group('isTomorrow across DST', () {
    // From midnight of a 25-hour day, +24h is 23:00 the SAME day.
    test('should find tomorrow from midnight of a fall-back day', () {
      expect(DateTime(2026, 11, 2).isTomorrow(now: DateTime(2026, 11, 1)), isTrue); // US
      expect(DateTime(2026, 10, 26).isTomorrow(now: DateTime(2026, 10, 25)), isTrue); // EU
    });

    // From late evening before a 23-hour day, +24h skips past the short day.
    test('should not skip the spring-forward day', () {
      expect(DateTime(2026, 3, 8, 12).isTomorrow(now: DateTime(2026, 3, 7, 23, 30)), isTrue); // US
      expect(
        DateTime(2026, 3, 29, 12).isTomorrow(now: DateTime(2026, 3, 28, 23, 30)),
        isTrue,
      ); // EU
    });

    test('should keep UTC behavior unchanged', () {
      expect(DateTime.utc(2026, 3, 8).isTomorrow(now: DateTime.utc(2026, 3, 7, 23, 30)), isTrue);
      expect(DateTime.utc(2026, 3, 9).isTomorrow(now: DateTime.utc(2026, 3, 7, 23, 30)), isFalse);
    });
  });

  group('isYesterday across DST', () {
    // Just after midnight following a 23-hour day, -24h lands two days back.
    test('should not skip the spring-forward day', () {
      expect(DateTime(2026, 3, 8, 12).isYesterday(now: DateTime(2026, 3, 9, 0, 30)), isTrue); // US
      expect(
        DateTime(2026, 3, 29, 12).isYesterday(now: DateTime(2026, 3, 30, 0, 30)),
        isTrue,
      ); // EU
    });

    // Late on a 25-hour day, -24h is still the same calendar day.
    test('should find yesterday from late on a fall-back day', () {
      expect(DateTime(2026, 10, 31).isYesterday(now: DateTime(2026, 11, 1, 23, 30)), isTrue); // US
      expect(DateTime(2026, 10, 24).isYesterday(now: DateTime(2026, 10, 25, 23, 30)), isTrue); // EU
    });

    test('should roll back across a year boundary', () {
      expect(DateTime(2025, 12, 31, 23).isYesterday(now: DateTime(2026, 1, 1, 0, 5)), isTrue);
    });
  });

  group('isOlderThanYesterday across DST', () {
    // Yesterday was 25 hours long: start-of-today minus 24h is 01:00 yesterday,
    // so 00:30 yesterday was wrongly reported as older than yesterday.
    test('should treat the first hour of a fall-back yesterday as yesterday', () {
      expect(
        DateTime(2026, 11, 1, 0, 30).isOlderThanYesterday(now: DateTime(2026, 11, 2, 12)),
        isFalse,
      ); // US
      expect(
        DateTime(2026, 10, 25, 0, 30).isOlderThanYesterday(now: DateTime(2026, 10, 26, 12)),
        isFalse,
      ); // EU
    });

    // Yesterday was 23 hours long: start-of-today minus 24h is 23:00 two days
    // back, so 23:30 two days back was wrongly reported as not older.
    test('should treat the last hour before a spring-forward yesterday as older', () {
      expect(
        DateTime(2026, 3, 7, 23, 30).isOlderThanYesterday(now: DateTime(2026, 3, 9, 12)),
        isTrue,
      ); // US
      expect(
        DateTime(2026, 3, 28, 23, 30).isOlderThanYesterday(now: DateTime(2026, 3, 30, 12)),
        isTrue,
      ); // EU
    });

    // Regression: the boundary was built with the LOCAL constructor from a UTC
    // now's fields, a different instant than UTC midnight (off by the offset).
    test('should build the boundary in UTC when now is UTC', () {
      final DateTime now = DateTime.utc(2026, 6, 15, 12);
      expect(DateTime.utc(2026, 6, 14, 2).isOlderThanYesterday(now: now), isFalse);
      expect(DateTime.utc(2026, 6, 13, 23).isOlderThanYesterday(now: now), isTrue);
      expect(DateTime.utc(2026, 6, 15, 2).isOlderThanToday(now: now), isFalse);
      expect(DateTime.utc(2026, 6, 14, 23).isOlderThanToday(now: now), isTrue);
    });

    test('should keep the exclusive start-of-yesterday boundary', () {
      final DateTime now = DateTime(2026, 6, 15, 12);
      expect(DateTime(2026, 6, 14).isOlderThanYesterday(now: now), isFalse);
      expect(DateTime(2026, 6, 13, 23, 59, 59).isOlderThanYesterday(now: now), isTrue);
    });
  });
}
