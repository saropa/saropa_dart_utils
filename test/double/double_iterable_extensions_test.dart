import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/double/double_iterable_extensions.dart';
import 'package:saropa_dart_utils/iterable/occurrence.dart';

void main() {
  group('DoubleListExtensions', () {
    test('smallestOccurrence', () {
      expect(<double>[3.5, 1.2, 4.8, 1.2, 5.9, 9.1].smallestOccurrence(), equals(1.2));
      expect(<double>[].smallestOccurrence(), isNull);
    });

    test('biggestOccurrence', () {
      expect(<double>[3.5, 1.2, 4.8, 1.2, 5.9, 9.1].biggestOccurrence(), equals(9.1));
      expect(<double>[].biggestOccurrence(), isNull);
    });

    test('mostOccurrences', () {
      expect(
        <double>[3.5, 1.2, 4.8, 1.2, 5.9, 9.1, 1.2].mostOccurrences(),
        equals(Occurrence<double>(1.2, 3)),
      );
      expect(<double>[].mostOccurrences(), isNull);
    });

    test('leastOccurrences', () {
      expect(
        <double>[3.5, 1.2, 4.8, 1.2, 5.9, 9.1, 1.2].leastOccurrences(),
        anyOf(
          equals(Occurrence<double>(3.5, 1)),
          equals(Occurrence<double>(4.8, 1)),
          equals(Occurrence<double>(5.9, 1)),
          equals(Occurrence<double>(9.1, 1)),
        ),
      );
      expect(<double>[].leastOccurrences(), isNull);
    });
  });

  // BUG-004: NaN != NaN made a default map unreadable and both queries threw.
  group('mostOccurrences / leastOccurrences with NaN', () {
    test('should count every NaN as one value', () {
      final Occurrence<double>? most = <double>[double.nan, 1.0, double.nan].mostOccurrences();
      expect(most?.value.isNaN, isTrue);
      expect(most?.count, 2);
    });

    test('should handle a list holding only NaN', () {
      expect(<double>[double.nan].mostOccurrences()?.count, 1);
      expect(<double>[double.nan].leastOccurrences()?.value.isNaN, isTrue);
    });

    test('should find the least common value beside NaN', () {
      expect(
        <double>[double.nan, 1.0, double.nan].leastOccurrences(),
        equals(const Occurrence<double>(1.0, 1)),
      );
    });

    // 0 / 0 yields a NaN whose bits differ from double.nan on some platforms.
    test('should merge NaN values from different sources', () {
      final double zero = double.parse('0');
      expect(<double>[double.nan, zero / zero].mostOccurrences()?.count, 2);
    });

    test('should iterate a lazy source once', () {
      int calls = 0;
      final Iterable<double> source = <double>[1.0, 2.0].map((double v) {
        calls++;
        return v;
      });
      expect(source.mostOccurrences()?.count, 1);
      expect(calls, 2);
    });
  });
}
