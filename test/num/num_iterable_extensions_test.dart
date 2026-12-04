import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/num/num_iterable_extensions.dart';

void main() {
  group('NumIterableSumExtensions.average', () {
    test('should return the mean of the elements', () {
      expect(<int>[1, 2, 6].average, 3.0);
    });

    test('should return null when empty', () {
      expect(<num>[].average, isNull);
    });

    // BUG-037: the source was materialized for the count, then summed again.
    test('should iterate a lazy source exactly once', () {
      int calls = 0;
      // Each call yields a different value, so a second pass changes the sum.
      final Iterable<int> source = <int>[1, 2].map((int v) => v + 10 * calls++);
      expect(source.average, 6.5);
      expect(calls, 2);
    });
  });
}
