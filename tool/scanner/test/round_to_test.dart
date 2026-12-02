import 'package:saropa_scan/src/round_to.dart';
import 'package:test/test.dart';

void main() {
  group('roundTo', () {
    test('should round to the requested decimal places', () {
      expect(roundTo(3.14159, 2), 3.14);
      expect(roundTo(2.71828, 3), 2.718);
    });

    test('should round half up away from truncation at the last digit', () {
      // toStringAsFixed drives the rounding, so 0.126 -> 0.13.
      expect(roundTo(0.126, 2), 0.13);
    });

    test('should round negative values symmetrically', () {
      expect(roundTo(-1.2345, 2), -1.23);
      expect(roundTo(-0.999, 1), -1.0);
    });

    test('should round to a whole number for 0 digits', () {
      expect(roundTo(2.6, 0), 3.0);
      expect(roundTo(2.4, 0), 2.0);
      expect(roundTo(-2.6, 0), -3.0);
    });

    test('should return a value already within precision unchanged', () {
      expect(roundTo(1.5, 3), 1.5);
      expect(roundTo(0, 2), 0.0);
    });

    test('should pass NaN through instead of throwing', () {
      // Old double.parse('NaN') worked, but the fallback guarantees no throw
      // for any degenerate input; NaN != NaN so check isNaN.
      expect(roundTo(double.nan, 2).isNaN, isTrue);
    });

    test('should pass Infinity and -Infinity through', () {
      expect(roundTo(double.infinity, 2), double.infinity);
      expect(roundTo(double.negativeInfinity, 2), double.negativeInfinity);
    });
  });
}
