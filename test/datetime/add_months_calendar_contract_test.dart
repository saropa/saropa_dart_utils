import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/datetime/date_time_arithmetic_extensions.dart';

/// Pins the calendar-month contract of the existing Jiffy-backed `addMonths`.
///
/// A dedicated `addCalendarMonths` was requested (clamp to the target month's
/// last day, keep time of day and UTC/local kind, negative months, year
/// boundaries). `addMonths` already behaves exactly that way, so it is reused
/// instead of adding a duplicate; these tests lock the behavior so a Jiffy
/// upgrade that changes it fails loudly. DST-pinned cases bite only in a zone
/// whose change falls between the dates (US Eastern locally, Europe/London in
/// CI); the expected values hold in every zone.
void main() {
  group('addMonths calendar-month contract', () {
    test('should clamp to the last day of the target month', () {
      expect(DateTime(2024, 1, 31).addMonths(1), DateTime(2024, 2, 29)); // leap
      expect(DateTime(2023, 1, 31).addMonths(13), DateTime(2024, 2, 29));
      expect(DateTime(2024, 5, 31).addMonths(1), DateTime(2024, 6, 30));
    });

    test('should move backward and across year boundaries', () {
      expect(DateTime(2024, 1, 31).addMonths(-2), DateTime(2023, 11, 30));
      expect(DateTime(2024, 3, 31, 7).addMonths(-1), DateTime(2024, 2, 29, 7));
      expect(DateTime(2024, 3, 31).addMonths(-25), DateTime(2022, 2, 28));
      expect(DateTime(2025, 12, 15).addMonths(1), DateTime(2026, 1, 15));
    });

    test('should keep the full time of day', () {
      final DateTime r = DateTime(2024, 1, 15, 1, 2, 3, 4, 5).addMonths(1);
      expect(r, DateTime(2024, 2, 15, 1, 2, 3, 4, 5));
    });

    test('should keep UTC input UTC with its time of day', () {
      final DateTime r = DateTime.utc(2024, 1, 31, 9, 30).addMonths(1);
      expect(r, DateTime.utc(2024, 2, 29, 9, 30));
      expect(r.isUtc, isTrue);
    });

    test('should keep local input local', () {
      expect(DateTime(2024, 6, 1).addMonths(1).isUtc, isFalse);
    });

    // Calendar-field stepping, not elapsed time: noon stays noon across DST.
    test('should keep the wall-clock time across DST changes', () {
      expect(DateTime(2026, 2, 15, 12).addMonths(1), DateTime(2026, 3, 15, 12)); // US spring
      expect(DateTime(2026, 10, 15, 12).addMonths(1), DateTime(2026, 11, 15, 12)); // US fall
      expect(DateTime(2026, 3, 15, 12).addMonths(1), DateTime(2026, 4, 15, 12)); // EU spring
      expect(DateTime(2026, 10, 20, 12).addMonths(1), DateTime(2026, 11, 20, 12)); // EU fall
    });
  });
}
