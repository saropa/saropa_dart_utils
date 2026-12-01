import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/governor/lease.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('hbtoken'));
  tearDown(() => root.deleteSync(recursive: true));

  for (final isolate in <bool>[false, true]) {
    test(
      'a holder whose lease was recovered stops refreshing the new holder heartbeat (isolate: $isolate)',
      () async {
        final lock = p.join(root.path, 'scan.lock');
        final a = FileLease(
          lock,
          heartbeatEvery: const Duration(milliseconds: 50),
          useIsolate: isolate,
        );
        expect(a.tryAcquire(LeaseInfo.mine('scan')).ok, isTrue);
        await a.startHeartbeat();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(File('$lock.hb').existsSync(), isTrue);
        // Another process recovers the lease: the lock file now carries a different token.
        File(lock).writeAsStringSync(
          LeaseInfo.mine('scan').toJson().toString().isEmpty
              ? ''
              : '{"pid":1,"startedAt":"${DateTime.now().toUtc().toIso8601String()}","command":"other","token":"other-token"}',
        );
        File('$lock.hb').deleteSync();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(
          File('$lock.hb').existsSync(),
          isFalse,
          reason: 'old holder must not recreate the new holder heartbeat',
        );
        a.release();
        expect(
          File(lock).existsSync(),
          isTrue,
          reason: 'release must not delete the new holder lock',
        );
      },
    );
  }
}
