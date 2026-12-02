import 'package:test/test.dart';

import '../../bench/src/cli_args.dart';

void main() {
  group('parseIntArg', () {
    test('should parse a valid integer', () {
      expect(parseIntArg('top', '42'), 42);
      expect(parseIntArg('offset', '-7'), -7);
    });

    test('should trim surrounding whitespace before parsing', () {
      // Shell quoting can leave stray spaces; int.parse would have rejected them.
      expect(parseIntArg('top', '  15 \n'), 15);
    });

    test('should return the fallback when raw is null', () {
      expect(parseIntArg('top', null, fallback: 9), 9);
    });

    test(
        'should throw naming the flag and quoting the value when non-numeric even with fallback',
        () {
      // Fallback is for an absent flag only; a typo must not be masked.
      expect(
        () => parseIntArg('top', 'abc', fallback: 3),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            allOf(contains('--top'), contains('"abc"')),
          ),
        ),
      );
    });

    test('should throw ArgumentError naming the flag when null and no fallback',
        () {
      expect(
        () => parseIntArg('top', null),
        throwsA(
          isA<ArgumentError>()
              .having((e) => e.message, 'message', contains('--top')),
        ),
      );
    });

    test('should throw ArgumentError naming the flag for non-numeric input',
        () {
      expect(
        () => parseIntArg('limit', 'x1'),
        throwsA(
          isA<ArgumentError>()
              .having((e) => e.message, 'message', contains('--limit')),
        ),
      );
    });

    test('should reject empty and whitespace-only input without a fallback',
        () {
      expect(() => parseIntArg('top', ''), throwsArgumentError);
      expect(() => parseIntArg('top', '   '), throwsArgumentError);
    });

    test('should reject a decimal for an integer flag', () {
      expect(() => parseIntArg('top', '1.5'), throwsArgumentError);
    });

    test('should treat a digit string that overflows int as invalid', () {
      // Overflow (beyond 2^63-1) is unparsable on the VM; must not crash.
      const overflow = '99999999999999999999999';
      expect(() => parseIntArg('top', overflow), throwsArgumentError);
      // Fallback must not mask an unparsable (non-null) value.
      expect(
          () => parseIntArg('top', overflow, fallback: 1), throwsArgumentError);
    });
  });

  group('parseDoubleArg', () {
    test('should parse a valid number', () {
      expect(parseDoubleArg('ratio', '0.75'), 0.75);
      expect(parseDoubleArg('ratio', '3'), 3.0);
      expect(parseDoubleArg('ratio', '-1.5'), -1.5);
    });

    test('should trim surrounding whitespace before parsing', () {
      expect(parseDoubleArg('ratio', ' 2.5 '), 2.5);
    });

    test('should return the fallback only when raw is null', () {
      expect(parseDoubleArg('ratio', null, fallback: 0.5), 0.5);
      // Non-null garbage must throw even when a fallback exists.
      expect(() => parseDoubleArg('ratio', 'nope', fallback: 0.25),
          throwsArgumentError);
    });

    test('should throw ArgumentError naming the flag when null and no fallback',
        () {
      expect(
        () => parseDoubleArg('ratio', null),
        throwsA(
          isA<ArgumentError>()
              .having((e) => e.message, 'message', contains('--ratio')),
        ),
      );
    });

    test('should throw ArgumentError for non-numeric input', () {
      expect(() => parseDoubleArg('ratio', 'abc'), throwsArgumentError);
    });

    test('should accept a huge literal as infinity rather than overflow-fail',
        () {
      // double.tryParse saturates to Infinity instead of returning null.
      expect(parseDoubleArg('ratio', '1e999'), double.infinity);
    });
  });
}
