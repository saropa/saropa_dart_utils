import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/caching/ttl_cache.dart';

// Expiry tests drive TtlCache through its injectable clock, because a real delay
// fails under load whenever it overshoots the TTL. The one test of the default
// clock sleeps, in the direction where overshooting is harmless.
void main() {
  group('TtlCache', () {
    test('ttl getter reflects the configured duration', () {
      expect(TtlCache<String, int>(const Duration(minutes: 5)).ttl, const Duration(minutes: 5));
    });

    test('get returns a freshly stored value', () {
      final TtlCache<String, int> c = TtlCache<String, int>(const Duration(minutes: 5))
        ..set('x', 1);
      expect(c.get('x'), 1);
    });

    test('get returns null for an absent key', () {
      expect(TtlCache<String, int>(const Duration(minutes: 5)).get('nope'), isNull);
    });

    test('returns null after the entry expires and purges it', () {
      // Virtual clock: time moves only when the test assigns it.
      DateTime time = DateTime.utc(2026);
      final TtlCache<String, int> c = TtlCache<String, int>(
        const Duration(milliseconds: 20),
        now: () => time,
      )..set('x', 1);
      // Just past the 20ms TTL.
      time = time.add(const Duration(milliseconds: 21));
      expect(c.get('x'), isNull); // expired
      expect(c.toString(), contains('length: 0')); // purged on read
    });

    test('expires entries on the default clock when now is omitted', () async {
      // Real time on purpose: this is the only cover for the DateTime.now
      // default. Load cannot make it fail, because a late wake-up only moves the
      // read further past the 1ms TTL.
      final TtlCache<String, int> c = TtlCache<String, int>(const Duration(milliseconds: 1))
        ..set('x', 1);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(c.get('x'), isNull);
    });

    test('returns the value while still within the TTL', () {
      final TtlCache<String, int> c = TtlCache<String, int>(const Duration(seconds: 30))
        ..set('x', 1);
      expect(c.get('x'), 1);
    });

    test('returns the value at the exact expiry instant', () {
      // Pins the boundary, which only an injected clock can hit precisely.
      DateTime time = DateTime.utc(2026);
      final TtlCache<String, int> c = TtlCache<String, int>(
        const Duration(milliseconds: 20),
        now: () => time,
      )..set('x', 1);
      time = time.add(const Duration(milliseconds: 20));
      expect(c.get('x'), 1);
    });

    test('re-setting a key refreshes its expiry', () {
      // Virtual clock, so a busy machine cannot push the read past the TTL.
      DateTime time = DateTime.utc(2026);
      final TtlCache<String, int> c = TtlCache<String, int>(
        const Duration(milliseconds: 60),
        now: () => time,
      )..set('x', 1);
      time = time.add(const Duration(milliseconds: 40));
      c.set('x', 2); // refresh expiry to 60ms from now
      time = time.add(const Duration(milliseconds: 40)); // 80ms total, 40ms since refresh
      expect(c.get('x'), 2); // still valid because expiry was reset
    });

    test('clear removes all entries', () {
      final TtlCache<String, int> c = TtlCache<String, int>(const Duration(minutes: 5))
        ..set('a', 1)
        ..set('b', 2)
        ..clear();
      expect(c.get('a'), isNull);
      expect(c.toString(), contains('length: 0'));
    });

    test('toString reports ttl and length', () {
      final TtlCache<String, int> c = TtlCache<String, int>(const Duration(seconds: 2))
        ..set('a', 1);
      expect(c.toString(), 'TtlCache(ttl: 0:00:02.000000, length: 1)');
    });
  });
}
