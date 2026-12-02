import 'package:saropa_scan/src/governor/sampler.dart';
import 'package:test/test.dart';

void main() {
  group('MacSampler.parseVmStat', () {
    // Pages are 3 MB-multiples of the page size so the MB math is exact.
    const String pages =
        'Pages free: 1000.\nPages inactive: 500.\nPages speculative: 100.\n';

    test('should use the header page size when it parses', () {
      // WHY: 16384-byte pages (Apple silicon) must scale the result; 1600 pages * 16384 / 1 MiB = 25.
      final String s = 'page size of 16384 bytes\n$pages';
      expect(MacSampler.parseVmStat(s), 1600 * 16384 ~/ (1024 * 1024));
    });

    test('should return null when the page size matches but overflows int', () {
      // WHY: a matched-but-unparseable header means corrupt output; guessing 4096 would hide it.
      final String s = 'page size of 99999999999999999999 bytes\n$pages';
      expect(MacSampler.parseVmStat(s), isNull);
    });

    test('should default to 4096 when the header is absent', () {
      // WHY: 4096 is only a safe default when there is no header at all.
      expect(MacSampler.parseVmStat(pages), 1600 * 4096 ~/ (1024 * 1024));
    });
  });
}
