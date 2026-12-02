import 'package:saropa_scan/src/verify/exec_sandbox.dart';
import 'package:test/test.dart';

void main() {
  group('rssExceedsLimit', () {
    test('should kill (true) when a valid RSS is over the limit', () {
      // WHY: 2 MiB resident against a 1 MiB cap must trigger the watchdog.
      expect(
          rssExceedsLimit(
              'Name: x\nVmRSS:\t2048 kB\n'.replaceAll('\t', ' '), 1024 * 1024),
          isTrue);
    });

    test('should not kill when RSS is under the limit', () {
      expect(rssExceedsLimit('VmRSS: 512 kB\n', 1024 * 1024), isFalse);
    });

    test('should not kill when the RSS figure overflows int', () {
      // WHY: an unparseable reading means "no reading"; never kill on garbage.
      expect(rssExceedsLimit('VmRSS: 99999999999999999999 kB\n', 1), isFalse);
    });

    test('should not kill when no VmRSS line exists', () {
      expect(rssExceedsLimit('Name: x\n', 1), isFalse);
    });
  });
}
