import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/datetime/recurrence_iterator_utils.dart';
import 'package:saropa_dart_utils/datetime/rrule_parse_utils.dart';

/// Regression: weekly occurrences took their time of day from the stepped
/// anchor, so once an anchor landed in a spring-forward gap (02:30 -> 03:30)
/// every later week kept 03:30. Occurrences now take the time from `start`.
///
/// Bites only in a zone with the gap on the pinned date (US Eastern Mar 8,
/// 2026; Europe/London Mar 29, 2026); the expected values hold in every zone.
void main() {
  group('expandRecurrence weekly across a spring-forward gap', () {
    test('should return to the start time of day after the gap week (US)', () {
      final List<DateTime> dates = expandRecurrence(
        parseRrule('FREQ=WEEKLY;COUNT=3'),
        DateTime(2026, 3, 1, 2, 30),
      ).toList();
      expect(dates, <DateTime>[
        DateTime(2026, 3, 1, 2, 30),
        DateTime(2026, 3, 8, 2, 30), // nonexistent in US Eastern: resolves forward
        DateTime(2026, 3, 15, 2, 30),
      ]);
    });

    test('should return to the start time of day after the gap week (EU)', () {
      final List<DateTime> dates = expandRecurrence(
        parseRrule('FREQ=WEEKLY;COUNT=3'),
        DateTime(2026, 3, 22, 1, 30),
      ).toList();
      expect(dates.last, DateTime(2026, 4, 5, 1, 30));
    });
  });
}
