import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/datetime/timebox_exception.dart';

void main() {
  group('TimeboxException', () {
    test('exposes the message', () {
      expect(TimeboxException('boom').message, 'boom');
    });

    test('toString wraps the message', () {
      expect(TimeboxException('boom').toString(), 'TimeboxException(boom)');
    });
  });

  group('timebox', () {
    test('returns the result when fn completes in time', () async {
      final int result = await timebox<int>(
        () async => 42,
        const Duration(seconds: 5),
      );
      expect(result, 42);
    });

    test('returns onTimeout result when fn is too slow', () async {
      final int result = await timebox<int>(
        () async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return 1;
        },
        const Duration(milliseconds: 10),
        onTimeout: 99,
      );
      expect(result, 99);
    });

    // Regression: the timer's completer error used to escape to the zone as an
    // unhandled error and fail the test.
    test('throws TimeboxException when slow and no onTimeout given', () async {
      await expectLater(
        timebox<int>(
          () async {
            await Future<void>.delayed(const Duration(milliseconds: 200));
            return 1;
          },
          const Duration(milliseconds: 10),
        ),
        throwsA(isA<TimeboxException>()),
      );
    });

    // Regression: an error from fn used to be delivered twice (returned future
    // plus an unhandled completer error).
    test('rethrows an error raised by fn', () async {
      await expectLater(
        timebox<int>(
          () async => throw StateError('inner failure'),
          const Duration(seconds: 5),
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}
