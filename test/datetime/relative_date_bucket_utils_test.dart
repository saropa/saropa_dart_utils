import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/datetime/relative_date_bucket_utils.dart';

void main() {
  group('relativeDateBucket', () {
    final DateTime today = DateTime(2023, 6, 15);

    test('same day returns "today" (ignores time component)', () {
      expect(relativeDateBucket(DateTime(2023, 6, 15, 23), today), 'today');
    });

    test('one day ago returns "yesterday"', () {
      expect(relativeDateBucket(DateTime(2023, 6, 14), today), 'yesterday');
    });

    test('two days ago returns "last 7 days"', () {
      expect(relativeDateBucket(DateTime(2023, 6, 13), today), 'last 7 days');
    });

    test('seven days ago is still "last 7 days" (upper boundary)', () {
      expect(relativeDateBucket(DateTime(2023, 6, 8), today), 'last 7 days');
    });

    test('eight days ago crosses into "last 30 days"', () {
      expect(relativeDateBucket(DateTime(2023, 6, 7), today), 'last 30 days');
    });

    test('thirty days ago is still "last 30 days" (upper boundary)', () {
      expect(relativeDateBucket(DateTime(2023, 5, 16), today), 'last 30 days');
    });

    test('thirty-one days ago returns "older"', () {
      expect(relativeDateBucket(DateTime(2023, 5, 15), today), 'older');
    });

    test('future date returns "older" (negative days)', () {
      expect(relativeDateBucket(DateTime(2023, 6, 16), today), 'older');
    });
  });

  // Regression: day counts came from the elapsed time between LOCAL midnights,
  // so a span containing a 23-hour day truncated to one day short. These hold in
  // every zone but only fail against the old code where the pinned date is a
  // spring-forward day: Mar 8, 2026 (US) or Mar 29, 2026 (Europe/London).
  group('relativeDateBucket across spring-forward', () {
    test('should call the 23-hour day "yesterday" on the next day', () {
      expect(relativeDateBucket(DateTime(2026, 3, 8), DateTime(2026, 3, 9)), 'yesterday'); // US
      expect(relativeDateBucket(DateTime(2026, 3, 29), DateTime(2026, 3, 30)), 'yesterday'); // EU
    });

    test('should keep the 7 and 30 day boundaries exact', () {
      expect(relativeDateBucket(DateTime(2026, 3, 1), DateTime(2026, 3, 9)), 'last 30 days'); // US
      expect(relativeDateBucket(DateTime(2026, 2, 7), DateTime(2026, 3, 10)), 'older'); // US
      expect(
        relativeDateBucket(DateTime(2026, 3, 22), DateTime(2026, 3, 30)),
        'last 30 days',
      ); // EU
      expect(relativeDateBucket(DateTime(2026, 2, 28), DateTime(2026, 3, 31)), 'older'); // EU
    });

    test('should count calendar fields for UTC and mixed-kind input', () {
      expect(relativeDateBucket(DateTime.utc(2026, 3, 8, 23), DateTime(2026, 3, 9)), 'yesterday');
      expect(relativeDateBucket(DateTime(2026, 3, 8), DateTime.utc(2026, 3, 9, 1)), 'yesterday');
    });
  });
}
