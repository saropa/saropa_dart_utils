import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/datetime/quiet_hours_utils.dart';

void main() {
  group('QuietWindow', () {
    test('should reject a zero-length window', () {
      expect(() => QuietWindow(600, 600), throwsA(isA<AssertionError>()));
    });

    test('containsMinute should honor a same-day window', () {
      const QuietWindow w = QuietWindow(540, 1020); // 9:00–17:00
      expect(w.containsMinute(600), isTrue);
      expect(w.containsMinute(1020), isFalse); // end exclusive
      expect(w.containsMinute(500), isFalse);
    });

    test('containsMinute should honor a wrapped window', () {
      const QuietWindow w = QuietWindow(1320, 420); // 22:00–07:00
      expect(w.containsMinute(1380), isTrue); // 23:00 (evening tail)
      expect(w.containsMinute(60), isTrue); // 01:00 (morning head)
      expect(w.containsMinute(600), isFalse); // 10:00 (daytime)
      expect(w.containsMinute(420), isFalse); // 07:00 end exclusive
    });
  });

  group('QuietHours', () {
    final QuietHours overnight = QuietHours.daily(1320, 420); // 22:00–07:00

    group('isQuiet', () {
      test('should be true late at night and early morning', () {
        expect(overnight.isQuiet(DateTime(2026, 6, 1, 23)), isTrue);
        expect(overnight.isQuiet(DateTime(2026, 6, 1, 6, 30)), isTrue);
      });

      test('should be false during the day', () {
        expect(overnight.isQuiet(DateTime(2026, 6, 1, 12)), isFalse);
        expect(overnight.isQuiet(DateTime(2026, 6, 1, 7)), isFalse); // exactly end
      });
    });

    group('quietUntil', () {
      test('should return null outside quiet hours', () {
        expect(overnight.quietUntil(DateTime(2026, 6, 1, 12)), isNull);
      });

      test('should end the next morning when quiet started in the evening', () {
        // 23:00 Mon → quiet until 07:00 Tue.
        expect(
          overnight.quietUntil(DateTime(2026, 6, 1, 23)),
          equals(DateTime(2026, 6, 2, 7)),
        );
      });

      test('should end the same morning when quiet started after midnight', () {
        // 02:00 Tue → quiet until 07:00 Tue.
        expect(
          overnight.quietUntil(DateTime(2026, 6, 2, 2)),
          equals(DateTime(2026, 6, 2, 7)),
        );
      });

      test('should chain adjacent windows into one stretch', () {
        // 22:00–23:00 then 23:00–07:00 are back-to-back → ends at 07:00.
        final QuietHours chained = QuietHours(<QuietWindow>[
          QuietWindow(1320, 1380), // 22:00–23:00
          QuietWindow(1380, 420), // 23:00–07:00 (wraps)
        ]);

        expect(
          chained.quietUntil(DateTime(2026, 6, 1, 22, 30)),
          equals(DateTime(2026, 6, 2, 7)),
        );
      });
    });

    // Regression: where clocks fall back, the repeated hour happens twice and the
    // window end resolved to its FIRST occurrence, which for an input in the
    // second pass lay before the input. US Eastern (Nov 1, 2026) and
    // Europe/London (Oct 25, 2026) repeat 01:00-02:00; elsewhere these pass
    // trivially.
    group('quietUntil in a repeated fall-back hour', () {
      final QuietHours smallHours = QuietHours.daily(60, 105); // 01:00-01:45

      test('should never end before the input on either fall-back day', () {
        // Real instants minute by minute, so both passes are covered without
        // naming a zone's offset. Eight hours from each start spans the repeat.
        final List<DateTime> instants = <DateTime>[
          for (final DateTime from in <DateTime>[
            DateTime.utc(2026, 10, 24, 22), // Europe/London
            DateTime.utc(2026, 11, 1, 2), // US Eastern
          ])
            for (int m = 0; m < 8 * 60; m++) from.add(Duration(minutes: m)).toLocal(),
        ];
        for (final DateTime at in instants) {
          final DateTime? until = smallHours.quietUntil(at);
          // Null means not quiet at all, which cannot end too early.
          expect(until == null || until.isAfter(at), isTrue, reason: '$at -> $until');
        }
      });

      test('should end at the second 01:45 for an input in the second pass', () {
        final DateTime? at = _secondPassOneThirty();
        if (at == null) {
          markTestSkipped('host zone is neither US Eastern nor Europe/London');
          return;
        }
        // 15 minutes later is 01:45 on the same pass.
        expect(smallHours.quietUntil(at), at.add(const Duration(minutes: 15)));
      });

      test('should chain adjacent windows inside the second pass', () {
        final DateTime? at = _secondPassOneThirty();
        if (at == null) {
          markTestSkipped('host zone is neither US Eastern nor Europe/London');
          return;
        }
        final QuietHours chained = QuietHours(<QuietWindow>[
          const QuietWindow(60, 105), // 01:00-01:45
          const QuietWindow(105, 150), // 01:45-02:30
        ]);
        // 02:30 is one real hour after the second 01:30.
        expect(chained.quietUntil(at), at.add(const Duration(hours: 1)));
      });
    });

    test('should support multiple independent windows', () {
      final QuietHours lunchAndNight = QuietHours(<QuietWindow>[
        QuietWindow(720, 780), // 12:00–13:00 lunch
        QuietWindow(1320, 420), // overnight
      ]);

      expect(lunchAndNight.isQuiet(DateTime(2026, 6, 1, 12, 30)), isTrue);
      expect(
        lunchAndNight.quietUntil(DateTime(2026, 6, 1, 12, 30)),
        equals(DateTime(2026, 6, 1, 13)),
      );
      expect(lunchAndNight.isQuiet(DateTime(2026, 6, 1, 15)), isFalse);
    });

    test('should preserve UTC-ness of the result', () {
      final DateTime? until = overnight.quietUntil(DateTime.utc(2026, 6, 1, 23));
      expect(until, equals(DateTime.utc(2026, 6, 2, 7)));
      expect(until!.isUtc, isTrue);
    });
  });
}

/// The 2026 fall-back instant that reads 01:30 for the SECOND time in the host
/// zone (US Eastern or Europe/London offsets), or null in any other zone. A UTC
/// host also matches the London entry, where the expectations hold with no
/// repeat to exercise.
DateTime? _secondPassOneThirty() {
  // Each instant paired with the standard-time offset it must carry.
  for (final (DateTime utc, Duration offset) in <(DateTime, Duration)>[
    (DateTime.utc(2026, 11, 1, 6, 30), const Duration(hours: -5)),
    (DateTime.utc(2026, 10, 25, 1, 30), Duration.zero),
  ]) {
    final DateTime local = utc.toLocal();
    if (local.hour == 1 && local.minute == 30 && local.timeZoneOffset == offset) {
      return local;
    }
  }
  return null;
}
