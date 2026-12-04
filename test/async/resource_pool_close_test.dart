import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/async/resource_pool_utils.dart';

/// Close-path coverage for [ResourcePool], kept apart from the borrow-path
/// tests in resource_pool_utils_test.dart to hold each file under 200 lines.
void main() {
  group('ResourcePool.close', () {
    test('should dispose every idle resource and empty the pool', () async {
      int next = 0;
      final List<int> disposed = <int>[];
      final ResourcePool<int> pool = ResourcePool<int>(
        create: () async => ++next,
        maxSize: 3,
        onDispose: (int r) async => disposed.add(r),
      );
      // Borrow three at once so three distinct resources exist, then return all.
      final List<int> held = <int>[
        await pool.acquire(),
        await pool.acquire(),
        await pool.acquire(),
      ];
      held.forEach(pool.release);

      await pool.close();

      expect(disposed..sort(), equals(<int>[1, 2, 3]));
      expect(pool.idleCount, equals(0));
      expect(pool.inUseCount, equals(0));
    });

    test('should fail every waiting borrower with StateError', () async {
      final ResourcePool<int> pool = ResourcePool<int>(create: () async => 1, maxSize: 1);
      final int held = await pool.acquire();
      // Both park behind the single checked-out resource.
      final Future<int> w1 = pool.acquire();
      final Future<int> w2 = pool.acquire();
      expect(pool.waitingCount, equals(2));
      // Listen before closing: close fails the waiters immediately, and an
      // errored future with no listener is reported as an unhandled error.
      final Future<void> e1 = expectLater(w1, throwsStateError);
      final Future<void> e2 = expectLater(w2, throwsStateError);

      await pool.close();

      await Future.wait(<Future<void>>[e1, e2]);
      expect(pool.waitingCount, equals(0));
      pool.release(held); // late release after close only drops the count
      expect(pool.inUseCount, equals(0));
    });

    test('should stay consistent when close or acquire re-enters during disposal', () async {
      final Completer<void> gate = Completer<void>();
      final List<int> disposed = <int>[];
      late final ResourcePool<int> pool;
      pool = ResourcePool<int>(
        create: () async => 9,
        maxSize: 1,
        onDispose: (int r) async {
          await gate.future; // hold the first close mid-disposal
          disposed.add(r);
        },
      );
      await pool.use((int r) async => r);

      final Future<void> first = pool.close();
      // Re-entry while the first close is parked inside the disposer: the idle
      // list was already drained, so a second close disposes nothing twice.
      final Future<void> second = pool.close();
      await expectLater(pool.acquire(), throwsStateError);
      gate.complete();
      await Future.wait(<Future<void>>[first, second]);

      expect(disposed, equals(<int>[9]));
    });

    // Regression: one throwing disposer used to abort the loop, leaking every
    // later idle resource. All are now disposed before the error surfaces.
    test('should dispose all idle resources even if one disposer throws', () async {
      int next = 0;
      final List<int> disposed = <int>[];
      final ResourcePool<int> pool = ResourcePool<int>(
        create: () async => ++next,
        maxSize: 3,
        onDispose: (int r) async {
          if (r == 1) {
            throw StateError('dispose $r failed');
          }
          disposed.add(r);
        },
      );
      final List<int> held = <int>[
        await pool.acquire(),
        await pool.acquire(),
        await pool.acquire(),
      ];
      held.forEach(pool.release);

      await expectLater(pool.close(), throwsStateError);

      expect(disposed..sort(), equals(<int>[2, 3]));
      expect(pool.inUseCount, equals(0));
    });
  });
}
