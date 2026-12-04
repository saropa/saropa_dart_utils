// Guards the README code cards (assets/cards/*.png) against silent drift.
//
// The cards are static pixels, so an API rename or behavior change would leave them
// wrong with nothing failing. Each test mirrors one snippet in
// scripts/modules/cards_data.py and asserts the value printed on the card. If a test
// fails, either fix the regression or rerun `python scripts/make_cards.py` and
// update the expectation here.
import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/saropa_dart_utils.dart';

// Family emoji written as escapes so the invisible zero-width joiners cannot be lost.
const String _family = '\u{1F468}‍\u{1F469}‍\u{1F467}‍\u{1F466}';

void main() {
  group('README card examples', () {
    test('should match the String card', () {
      expect('$_family🎉🚀✨'.truncateWithEllipsis(2), equals('$_family🎉…'));
      expect('The quick brown fox'.truncateWithEllipsisPreserveWords(12), equals('The quick…'));
      expect('Crème Brûlée'.removeDiacritics(), equals('Creme Brulee'));
      expect('jane.doe@example.com'.redactEmail(), equals('j***@example.com'));
      expect('+1 (555) 123-4567'.redactPhone(), equals('+* (***) ***-4567'));
      expect('  too   many    spaces  '.compressSpaces(), equals('too many spaces'));
      expect('hour'.grammarArticle(), equals('an'));
    });

    test('should match the DateTime card', () {
      final DateTime friday = DateTime(2024, 3, 15);
      expect(DateTime(2024, 1, 31).addMonths(1), equals(DateTime(2024, 2, 29)));
      expect(DateTime(2024, 2, 29).addYears(1), equals(DateTime(2025, 2, 28)));
      expect(DateTime(1990, 5, 15).calculateAgeFromNow(now: DateTime(2026, 5, 14)), equals(35));
      expect(addBusinessDays(friday, 3), equals(DateTime(2024, 3, 20)));
      expect(relativeTimeString(DateTime(2024, 3, 12), clock: friday), equals('3 days ago'));
      expect(DateTime(2024, 3, 22).dayOfMonthOrdinal(), equals('22nd'));
    });

    test('should match the List card', () {
      // Deliberately null: the card shows the null-receiver case.
      List<int>? missing;
      expect([1, 2, 3].itemAt(10), isNull);
      expect(['🍎', '🍌', '🍎'].toUnique(), equals(['🍎', '🍌']));
      expect([1, null, 2, null, 1].toUnique(), equals([1, 2]));
      expect([1, 2, 3].equalsIgnoringOrder([3, 2, 1]), isTrue);
      expect(['tea', 'coffee', 'coffee'].topOccurrence(), equals('coffee'));
      expect([1, 2, 3, 4].exclude([2, 4]), equals([1, 3]));
      expect(missing.isListNullOrEmpty, isTrue);
    });

    test('should match the Map card', () {
      final json = <String, dynamic>{
        'user': {'name': 'Zoë', 'theme': 'dark'},
      };
      expect(json.getGrandchildString('user', 'name'), equals('Zoë'));
      expect(getNested(json, ['user', 'age'], 0), equals(0));
      expect(json.flattenKeys(), equals({'user.name': 'Zoë', 'user.theme': 'dark'}));
      expect(
        json.deepMerge({
          'user': {'theme': 'light'},
        }),
        equals({
          'user': {'name': 'Zoë', 'theme': 'light'},
        }),
      );
      expect({'a': 1, 'b': 2, 'c': 3}.pick(['a', 'c']), equals({'a': 1, 'c': 3}));
    });

    test('should match the Map card diff record', () {
      // Record order printed on the card: (added, removed, changed).
      final diff = mapDiff({'a': 1, 'b': 2}, {'b': 3, 'c': 4});
      expect(diff.$1, equals({'c': 4}));
      expect(diff.$2, equals({'a': 1}));
      expect(diff.$3, equals({'b': 3}));
    });

    test('should match the Number card', () {
      expect(22.ordinal(), equals('22nd'));
      expect(11.ordinal(), equals('11th'));
      expect(1500000.toCompactString(), equals('1.5M'));
      expect(parseCompactNumber('2.5M'), equals(2500000.0));
      expect(15.forceBetween(1, 10), equals(10));
      expect(10.divideSafe(0), equals(0.0));
      expect(0.1234.toPercentage(decimalPlaces: 1), equals('12.3%'));
    });

    test('should match the Async card retry and timeout', () async {
      var attempts = 0;
      final String retried = await retryWithBackoff(() async {
        if (++attempts < 3) throw Exception('flaky network');
        return 'ok on attempt $attempts';
      });
      final String timedOut = await timeoutWithFallback(
        future: Future.delayed(const Duration(seconds: 1), () => 'live'),
        timeout: const Duration(milliseconds: 50),
        fallback: 'cached',
      );
      expect(retried, equals('ok on attempt 3'));
      expect(timedOut, equals('cached'));
    });

    test('should match the Async card batching and memoization', () async {
      var loads = 0;
      final loadConfig = memoizeFuture(() async => ++loads);
      expect(
        await mapBatched([1, 2, 3, 4, 5], (i) async => i * 10, batchSize: 2),
        equals([10, 20, 30, 40, 50]),
      );
      expect(await loadConfig(), equals(1));
      // Second call must return the cached value instead of loading again.
      expect(await loadConfig(), equals(1));
    });
  });
}
