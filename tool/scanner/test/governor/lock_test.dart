@Tags(['slow', 'exec'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/governor/governor.dart';
import 'package:test/test.dart';

/// Starts helper_lock.dart as a real subprocess.
Future<Process> spawn(Map<String, String> a) =>
    Process.start(Platform.resolvedExecutable, <String>[
      'run',
      'test/governor/helper_lock.dart',
      for (final e in a.entries) '${e.key}=${e.value}',
    ]);

/// Collected stdout lines of [p] with a way to await a marker.
class Out {
  Out(Process pr) {
    pr.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((
      l,
    ) {
      lines.add(l);
      for (final w in List<(String, Completer<void>)>.of(_waiters)) {
        if (l.startsWith(w.$1)) {
          _waiters.remove(w);
          w.$2.complete();
        }
      }
    });
    pr.stderr.drain<void>();
  }
  final List<String> lines = <String>[];
  final List<(String, Completer<void>)> _waiters =
      <(String, Completer<void>)>[];
  Future<void> waitFor(
    String prefix, {
    Duration timeout = const Duration(seconds: 30),
  }) {
    if (lines.any((l) => l.startsWith(prefix))) return Future<void>.value();
    final c = Completer<void>();
    _waiters.add((prefix, c));
    return c.future.timeout(timeout);
  }

  String get result =>
      lines.firstWhere((l) => l.startsWith('RESULT'), orElse: () => '');
}

void main() {
  late Directory tmp;
  late String root;
  late String slots;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gov_lock');
    root = p.join(tmp.path, 'proj')..toString();
    Directory(root).createSync();
    slots = p.join(tmp.path, 'slots');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test(
      'two real processes race for one project: exactly one scans, the other exits 75',
      () async {
    final a = await spawn(<String, String>{
      'root': root,
      'slots': slots,
      'lock': 'fail',
      'hold': '4000',
      'max': '5',
    });
    final b = await spawn(<String, String>{
      'root': root,
      'slots': slots,
      'lock': 'fail',
      'hold': '4000',
      'max': '5',
    });
    final oa = Out(a);
    final ob = Out(b);
    final codes = await Future.wait(<Future<int>>[a.exitCode, b.exitCode]);
    final results = <String>[oa.result, ob.result];
    expect(
      results.where((r) => r.startsWith('RESULT acquired')).length,
      1,
      reason: '$results',
    );
    expect(
      results.where((r) => r.startsWith('RESULT busy 75')).length,
      1,
      reason: '$results',
    );
    expect(codes..sort(), <int>[0, 75]);
    expect(
      File(p.join(root, '.saropa', 'scan', 'scan.lock')).existsSync(),
      isFalse,
      reason: 'released',
    );
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('stale pid: a crashed holder is recovered, with a note', () async {
    final a = await spawn(<String, String>{
      'root': root,
      'slots': slots,
      'lock': 'fail',
      'crash': '1',
      'max': '0',
    });
    final oa = Out(a);
    await a.exitCode;
    expect(oa.result, startsWith('RESULT acquired'));
    expect(
      File(p.join(root, '.saropa', 'scan', 'scan.lock')).existsSync(),
      isTrue,
      reason: 'crash leaves the lock',
    );
    final b = await spawn(<String, String>{
      'root': root,
      'slots': slots,
      'lock': 'fail',
      'hold': '50',
      'max': '0',
    });
    final ob = Out(b);
    expect(await b.exitCode, 0);
    expect(ob.result, contains('recovered a stale scan lock'));
    expect(ob.result, contains('is not running'));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('heartbeat is refreshed while held (separate isolate)', () async {
    final a = await spawn(<String, String>{
      'root': root,
      'slots': slots,
      'lock': 'fail',
      'hold': '2500',
      'hb': '200',
      'max': '0',
    });
    final oa = Out(a);
    await oa.waitFor('HOLDING');
    final hb = File(p.join(root, '.saropa', 'scan', 'scan.lock.hb'));
    final t1 = hb.statSync().modified;
    await Future<void>.delayed(const Duration(milliseconds: 900));
    final t2 = hb.statSync().modified;
    expect(t2.isAfter(t1), isTrue);
    await a.exitCode;
  }, timeout: const Timeout(Duration(seconds: 60)));

  group('in-process', () {
    String lockFile() => p.join(root, '.saropa', 'scan', 'scan.lock');

    test('heartbeat expiry: live pid but old heartbeat is stale', () {
      final a = FileLease(
        lockFile(),
        staleAfter: const Duration(seconds: 30),
        useIsolate: false,
      );
      expect(a.tryAcquire(LeaseInfo.mine('scan')).ok, isTrue);
      // Same live pid, heartbeat 5 minutes old.
      File('${lockFile()}.hb').setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 5)),
      );
      final b = FileLease(
        lockFile(),
        staleAfter: const Duration(seconds: 30),
        useIsolate: false,
      );
      expect(b.read()!.stale, isTrue);
      expect(b.read()!.staleReason, contains('no heartbeat'));
      final r = b.tryAcquire(LeaseInfo.mine('scan'));
      expect(r.ok, isTrue);
      expect(r.recovered, contains('no heartbeat'));
      // The old owner's release must not delete the new owner's lock.
      a.release();
      expect(File(lockFile()).existsSync(), isTrue);
      b.release();
      expect(File(lockFile()).existsSync(), isFalse);
    });

    test('fresh heartbeat + live pid is held, not stale', () {
      final a = FileLease(lockFile(), useIsolate: false);
      a.tryAcquire(LeaseInfo.mine('scan'));
      final b = FileLease(lockFile(), useIsolate: false);
      final r = b.tryAcquire(LeaseInfo.mine('scan'));
      expect(r.ok, isFalse);
      expect(r.holder!.stale, isFalse);
      expect(r.holder!.info!.pid, pid);
      a.release();
    });

    test(
        'dead pid detected via injected probe; unreadable fresh file counts as being created',
        () {
      final dead = FileLease(
        lockFile(),
        probe: (_) => false,
        useIsolate: false,
      );
      FileLease(
        lockFile(),
        useIsolate: false,
      ).tryAcquire(LeaseInfo.mine('scan'));
      expect(dead.read()!.staleReason, contains('not running'));
      File(lockFile()).writeAsStringSync(''); // half-created
      expect(FileLease(lockFile(), useIsolate: false).read()!.stale, isFalse);
      File(lockFile()).setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 1)),
      );
      File('${lockFile()}.hb').deleteSync();
      expect(
        FileLease(lockFile(), useIsolate: false).read()!.staleReason,
        contains('unreadable'),
      );
    });

    test('two recoverers of one stale lock: exactly one wins', () {
      FileLease(
        lockFile(),
        useIsolate: false,
      ).tryAcquire(LeaseInfo.mine('scan'));
      bool probe(int _) => false;
      final a = FileLease(lockFile(), probe: probe, useIsolate: false);
      final b = FileLease(
        lockFile(),
        probe: (int p) => p == pid,
        useIsolate: false,
      ); // b sees owner alive after a's takeover
      final ra = a.tryAcquire(LeaseInfo.mine('a'));
      final rb = b.tryAcquire(LeaseInfo.mine('b'));
      expect(ra.ok, isTrue);
      expect(rb.ok, isFalse);
    });

    test(
        'unwritable lock dir degrades: acquire proceeds with a note, never throws',
        () async {
      final blocker = File(p.join(tmp.path, 'afile'))..writeAsStringSync('x');
      final g = Governor(
        options: GovernorOptions(
          lock: LockPolicy.fail,
          maxConcurrentScans: 0,
          changePriority: false,
        ),
        sampler: FixedSampler(cores: 4),
        lister: FakeLister(const <ProcSample>[]),
      );
      final s = await g.session(
        p.join(blocker.path, 'sub'),
      ); // parent is a file
      final r = await s.acquire();
      expect(r.mayScan, isTrue);
      expect(r.notes.join(), contains('unavailable'));
      s.release();
    });
  });

  group('machine slots', () {
    test('max 1: second project is refused (75); max 2: both run', () async {
      final root2 = p.join(tmp.path, 'proj2')..toString();
      Directory(root2).createSync();
      final a = await spawn(<String, String>{
        'root': root,
        'slots': slots,
        'lock': 'fail',
        'hold': '3500',
        'max': '1',
      });
      final oa = Out(a);
      await oa.waitFor('HOLDING');
      final b = await spawn(<String, String>{
        'root': root2,
        'slots': slots,
        'lock': 'fail',
        'max': '1',
      });
      final ob = Out(b);
      expect(await b.exitCode, 75);
      expect(ob.result, startsWith('RESULT busy 75'));
      expect(
        File(p.join(root2, '.saropa', 'scan', 'scan.lock')).existsSync(),
        isFalse,
        reason: 'project lock released when the slot is refused',
      );
      final c = await spawn(<String, String>{
        'root': root2,
        'slots': slots,
        'lock': 'fail',
        'hold': '100',
        'max': '2',
      });
      final oc = Out(c);
      expect(await c.exitCode, 0);
      expect(oc.result, startsWith('RESULT acquired'));
      await a.exitCode;
    }, timeout: const Timeout(Duration(seconds: 90)));
  });

  group('wait / fail / attach', () {
    test('wait: blocks until the holder releases, then scans', () async {
      final a = await spawn(<String, String>{
        'root': root,
        'slots': slots,
        'lock': 'fail',
        'hold': '2500',
        'max': '0',
      });
      await Out(a).waitFor('HOLDING');
      final err = StringBuffer();
      final g = Governor(
        options: GovernorOptions(
          lock: LockPolicy.wait,
          lockTimeout: const Duration(seconds: 30),
          maxConcurrentScans: 0,
          changePriority: false,
          pollInterval: const Duration(milliseconds: 50),
        ),
        sampler: FixedSampler(cores: 4),
        lister: FakeLister(const <ProcSample>[]),
      );
      final s = await g.session(root, err: err);
      final r = await s.acquire();
      expect(r.mayScan, isTrue);
      expect(err.toString(), contains('another scan is running (pid '));
      expect(err.toString(), contains('waiting…'));
      s.release();
      await a.exitCode;
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('wait: times out with exit 75 (bounded, never forever)', () async {
      final a = await spawn(<String, String>{
        'root': root,
        'slots': slots,
        'lock': 'fail',
        'hold': '3000',
        'max': '0',
      });
      await Out(a).waitFor('HOLDING');
      final g = Governor(
        options: GovernorOptions(
          lock: LockPolicy.wait,
          lockTimeout: const Duration(milliseconds: 400),
          maxConcurrentScans: 0,
          changePriority: false,
          pollInterval: const Duration(milliseconds: 50),
        ),
        sampler: FixedSampler(cores: 4),
        lister: FakeLister(const <ProcSample>[]),
      );
      final s = await g.session(root, err: StringBuffer());
      final sw = Stopwatch()..start();
      final r = await s.acquire();
      expect(r.status, AcquireStatus.timeout);
      expect(r.exitCode, 75);
      expect(r.message, contains('giving up'));
      expect(sw.elapsedMilliseconds, lessThan(3000));
      await a.exitCode;
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('fail: immediate, distinct code and message', () async {
      final a = await spawn(<String, String>{
        'root': root,
        'slots': slots,
        'lock': 'fail',
        'hold': '2500',
        'max': '0',
      });
      await Out(a).waitFor('HOLDING');
      final g = Governor(
        options: GovernorOptions(
          lock: LockPolicy.fail,
          maxConcurrentScans: 0,
          changePriority: false,
        ),
        sampler: FixedSampler(cores: 4),
        lister: FakeLister(const <ProcSample>[]),
      );
      final r = await (await g.session(root)).acquire();
      expect(r.status, AcquireStatus.busy);
      expect(exitTempFail, 75);
      expect(r.exitCode, 75);
      expect(r.message, contains('another scan is running in this project'));
      await a.exitCode;
    }, timeout: const Timeout(Duration(seconds: 90)));

    test(
      'attach: waits for the running scan, then reuses its last_run.json',
      () async {
        final a = await spawn(<String, String>{
          'root': root,
          'slots': slots,
          'lock': 'fail',
          'hold': '1500',
          'max': '0',
          'lastrun': '1',
          'fp': 'F1',
        });
        await Out(a).waitFor('HOLDING');
        final g = Governor(
          options: GovernorOptions(
            lock: LockPolicy.attach,
            lockTimeout: const Duration(seconds: 30),
            maxConcurrentScans: 0,
            changePriority: false,
            pollInterval: const Duration(milliseconds: 50),
          ),
          sampler: FixedSampler(cores: 4),
          lister: FakeLister(const <ProcSample>[]),
        );
        final s = await g.session(root, err: StringBuffer(), fingerprint: 'F1');
        final r = await s.acquire();
        expect(r.status, AcquireStatus.attached);
        expect(r.exitCode, 0);
        expect(File(r.lastRunPath!).existsSync(), isTrue);
        expect(
          File(p.join(root, '.saropa', 'scan', 'scan.lock')).existsSync(),
          isFalse,
          reason: 'attach holds nothing',
        );
        await a.exitCode;
      },
      timeout: const Timeout(Duration(seconds: 90)),
    );

    test(
        'attach with a different fingerprint does not reuse a stale result: waits, then scans itself',
        () async {
      final a = await spawn(<String, String>{
        'root': root,
        'slots': slots,
        'lock': 'fail',
        'hold': '1200',
        'max': '0',
        'lastrun': '1',
        'fp': 'OTHER',
      });
      await Out(a).waitFor('HOLDING');
      final g = Governor(
        options: GovernorOptions(
          lock: LockPolicy.attach,
          lockTimeout: const Duration(seconds: 30),
          maxConcurrentScans: 0,
          changePriority: false,
          pollInterval: const Duration(milliseconds: 50),
        ),
        sampler: FixedSampler(cores: 4),
        lister: FakeLister(const <ProcSample>[]),
      );
      final s = await g.session(root, err: StringBuffer(), fingerprint: 'MINE');
      final r = await s.acquire();
      expect(r.status, AcquireStatus.acquired);
      s.release();
      await a.exitCode;
    }, timeout: const Timeout(Duration(seconds: 90)));
  });
}
