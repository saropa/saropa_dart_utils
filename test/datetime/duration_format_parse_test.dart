import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/datetime/duration_format_utils.dart';
import 'package:saropa_dart_utils/datetime/duration_parse_utils.dart';

void main() {
  group('formatDuration', () {
    test('short format', () {
      expect(formatDuration(const Duration(hours: 2, minutes: 30)), '2h 30m');
    });
    test('zero', () {
      expect(formatDuration(Duration.zero, isIncludeSeconds: true), '0s');
    });
    // Covers the millisecond component, which no other case in this file reaches;
    // its declaration sits apart from the other units in formatDuration.
    test('appends milliseconds when requested', () {
      expect(
        formatDuration(
          const Duration(seconds: 2, milliseconds: 5),
          isIncludeMilliseconds: true,
        ),
        '2s 5ms',
      );
    });
    // Regression: Dart's % is non-negative, so -90 min used to format as
    // '23h 30m' (inHours -1 % 24 == 23). Negative durations now keep their
    // magnitude and carry a leading minus.
    test('should prefix a minus and keep the magnitude for a negative duration', () {
      expect(formatDuration(const Duration(minutes: -90)), '-1h 30m');
      expect(formatDuration(const Duration(hours: -25)), '-1d 1h');
    });
    test('should use the long form for a negative duration', () {
      expect(formatDuration(const Duration(minutes: -61), isShort: false), '-1 hour 1 minute');
    });
    test('should not print a minus on a zero label for a sub-second negative', () {
      // -500 ms rounds to no whole units; "-0s" would be misleading.
      expect(formatDuration(const Duration(milliseconds: -500)), '0s');
      // A non-zero unit is shown, so the minus applies. Previously this was
      // '-0s 500ms': the "0s" label leaked in beside the milliseconds.
      expect(
        formatDuration(const Duration(milliseconds: -500), isIncludeMilliseconds: true),
        '-500ms',
      );
    });
    test('should not prefix a zero-seconds label to sub-second milliseconds', () {
      expect(
        formatDuration(const Duration(milliseconds: 500), isIncludeMilliseconds: true),
        '500ms',
      );
      expect(
        formatDuration(
          const Duration(milliseconds: -1),
          isShort: false,
          isIncludeMilliseconds: true,
        ),
        '-1 ms',
      );
    });
    test('should keep the zero label unsigned when only microseconds remain', () {
      expect(formatDuration(const Duration(microseconds: -500), isIncludeMilliseconds: true), '0s');
      expect(formatDuration(Duration.zero, isShort: false), '0 seconds');
      expect(formatDuration(Duration.zero, isIncludeSeconds: false), '0s');
    });
    test('should drop milliseconds from a negative duration unless requested', () {
      expect(formatDuration(const Duration(milliseconds: -1500)), '-1s');
      expect(
        formatDuration(const Duration(milliseconds: -1500), isIncludeMilliseconds: true),
        '-1s 500ms',
      );
    });
  });
  group('parseDuration', () {
    test('parses 90m', () {
      expect(parseDuration('90m'), const Duration(minutes: 90));
    });
    test('parses 1.5h', () {
      expect(parseDuration('1.5h'), const Duration(hours: 1, minutes: 30));
    });
    test('invalid returns null', () {
      expect(parseDuration(''), isNull);
      expect(parseDuration('x'), isNull);
    });
  });
}
