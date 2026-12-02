import 'dart:io';

import 'package:saropa_scan/src/governor/governor.dart';
import 'package:saropa_scan/src/governor/platform.dart';
import 'package:test/test.dart';

void main() {
  group('coexistence detection (injected process lists)', () {
    test(
        'matches analysis server / saropa_lints / lsp_server, ignores unrelated and other scanners',
        () {
      expect(
        isAnalyzerCommand(
          '/usr/lib/dart/bin/dart language-server --protocol=lsp',
        ),
        isTrue,
      );
      expect(
        isAnalyzerCommand(
          'dart /sdk/bin/snapshots/analysis_server.dart.snapshot --lsp',
        ),
        isTrue,
      );
      expect(isAnalyzerCommand('dart run saropa_lints:lsp_server'), isTrue);
      expect(isAnalyzerCommand('node /app/server.js'), isFalse);
      expect(
        isAnalyzerCommand('dart run saropa_scan scan analysis_server_notes'),
        isFalse,
      );
    });

    test(
        'busy above 50% of a core combined; idle below; reason names saropa_lints',
        () async {
      var d = CoexistenceDetector(
        FakeLister(<ProcSample>[
          const ProcSample(1, 'analysis_server', 30),
          const ProcSample(2, 'dart saropa_lints', 35),
        ]),
      );
      var c = await d.detect();
      expect(c.busy, isTrue);
      expect(c.cpuPercent, 65);
      expect(c.reason, contains('saropa_lints'));
      d = CoexistenceDetector(
        FakeLister(<ProcSample>[const ProcSample(1, 'analysis_server', 10)]),
      );
      c = await d.detect();
      expect((c.detected, c.busy, c.reason), (true, false, null));
      c = await CoexistenceDetector(FakeLister(const <ProcSample>[])).detect();
      expect(c.detected, isFalse);
    });

    test(
      'result is cached within the ttl (one process-list scan per run window)',
      () async {
        final l = FakeLister(<ProcSample>[
          const ProcSample(1, 'analysis_server', 90),
        ]);
        final d = CoexistenceDetector(l);
        await d.detect();
        await d.detect();
        await d.detect();
        expect(l.calls, 1);
        await d.detect(force: true);
        expect(l.calls, 2);
      },
    );

    test('a failing lister never throws', () async {
      final d = CoexistenceDetector(_Boom());
      expect((await d.detect()).busy, isFalse);
    });

    test('ps output parser (macOS format)', () {
      const out = '''
  101  2.5 /usr/bin/foo
  202 88.0 /Users/x/dart-sdk/bin/dart language-server --protocol=lsp
  303 12.0 dart run saropa_lints:lsp_server
''';
      final procs = PsLister.parsePs(out);
      expect(procs.map((p) => p.pid), <int>[202, 303]);
      expect(procs.first.cpuPercent, 88);
    });

    test('Windows output parser', () {
      final procs = WindowsLister.parseWindows(
        '777\t55\tdart.exe analysis_server.dart.snapshot\r\n8\t1\tnotepad\r\n',
      );
      expect(procs.single.pid, 777);
    });

    test(
        'real Linux lister finds a fake analyzer process by cmdline and measures its CPU',
        () async {
      if (!Platform.isLinux) return markTestSkipped('Linux only');
      // A busy child whose command line contains "analysis_server".
      final child = await Process.start('sh', <String>[
        '-c',
        'while :; do :; done',
        'analysis_server',
      ]);
      addTearDown(child.kill);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final procs = await LinuxProcLister(
        window: const Duration(milliseconds: 300),
      ).list();
      final mine = procs.where((p) => p.pid == child.pid).toList();
      expect(mine, hasLength(1));
      expect(
        mine.single.cpuPercent,
        greaterThan(5),
      ); // a busy loop; exact share depends on machine load
    });
  });

  group('system sampler', () {
    test('parsers', () {
      expect(MacSampler.parseMacLoad('{ 1.52 1.40 1.35 }'), 1.52);
      expect(
        MacSampler.parseVmStat(
          'Mach Virtual Memory Statistics: (page size of 16384 bytes)\nPages free:    1000.\nPages inactive:  500.\nPages speculative: 100.\n',
        ),
        1600 * 16384 ~/ (1024 * 1024),
      );
      final w = WindowsSampler.parseWindows('2097152 16777216 40', 8);
      expect((w.freeMemMb, w.totalMemMb), (2048, 16384));
      expect(w.load1, closeTo(3.2, 0.001));
      expect(LinuxSampler.parseKb('MemAvailable:    8388608 kB'), 8192);
    });

    test(
        'real platform sampler returns sane values (or nulls) and falls back safely',
        () async {
      final s = await platformSampler().sample();
      expect(s.cores, greaterThan(0));
      if (Platform.isLinux) {
        expect(s.load1, isNotNull);
        expect(s.freeMemMb, greaterThan(0));
      }
    });

    test(
        'cached sampler: one underlying call within ttl; errors fall back to fixed values',
        () async {
      final f = FakeSampler(<SystemSample>[
        const SystemSample(cores: 4, load1: 1),
      ]);
      final c = CachedSampler(f, ttl: const Duration(seconds: 5));
      await c.sample();
      await c.sample();
      expect(f.calls, 1);
      final bad = CachedSampler(_BoomSampler());
      expect((await bad.sample()).cores, greaterThan(0));
    });
  });

  group('priority (best effort)', () {
    test(
        'issues renice/ionice on Linux through the injected runner; failures never throw',
        () async {
      if (!Platform.isLinux) return markTestSkipped('Linux command shape only');
      final calls = <String>[];
      final c = PriorityController(
        runner: (e, a) async {
          calls.add('$e ${a.join(' ')}');
          return QuietResult(0, '', '');
        },
      );
      final r = await c.apply(PriorityLevel.idle);
      expect(
        r.applied || (PriorityController.currentNice() ?? 0) >= 19,
        isTrue,
      );
      if (calls.isNotEmpty) {
        expect(calls.first, startsWith('renice -n 19 -p '));
        expect(calls.last, contains('ionice -c3'));
      }
      final failing = PriorityController(runner: (e, a) async => null);
      final r2 = await failing.apply(PriorityLevel.low);
      // A process that already runs at or below the target priority (e.g. started under `nice`)
      // legitimately counts as applied even when the renice command is unavailable.
      final alreadyLow = (PriorityController.currentNice() ?? 0) >= 10;
      expect(r2.applied, alreadyLow);
      if (!alreadyLow) expect(r2.detail, contains('unavailable'));
      expect(
        (await PriorityController().apply(PriorityLevel.normal)).applied,
        isFalse,
      );
    });

    test(
      'real renice lowers this process (skips cleanly when unsupported)',
      () async {
        if (!Platform.isLinux && !Platform.isMacOS)
          return markTestSkipped('needs renice');
        final before = PriorityController.currentNice();
        final r = await PriorityController().apply(PriorityLevel.low);
        if (!r.applied)
          return markTestSkipped('renice unavailable here: ${r.detail}');
        if (before != null)
          expect(PriorityController.currentNice(), greaterThanOrEqualTo(10));
      },
    );

    test(
      'never lowers toward a higher priority than the one we already have',
      () async {
        if (!Platform.isLinux) return markTestSkipped('Linux only');
        final cur = PriorityController.currentNice();
        if (cur == null) return markTestSkipped('nice unknown');
        final calls = <String>[];
        final c = PriorityController(
          runner: (e, a) async {
            calls.add(e);
            return QuietResult(0, '', '');
          },
        );
        await c.apply(cur >= 10 ? PriorityLevel.low : PriorityLevel.normal);
        if (cur >= 10) expect(calls, isEmpty);
      },
    );

    test(
      'session applies priority off the critical path and reports the result',
      () async {
        final calls = <String>[];
        final g = Governor(
          options: const GovernorOptions(
            maxConcurrentScans: 0,
            lock: LockPolicy.off,
          ),
          sampler: FixedSampler(cores: 4),
          lister: FakeLister(const <ProcSample>[]),
          priority: PriorityController(
            runner: (e, a) async {
              await Future<void>.delayed(const Duration(milliseconds: 80));
              calls.add(e);
              return QuietResult(0, '', '');
            },
          ),
        );
        final s = await g.session('/x');
        final sw = Stopwatch()..start();
        await s.acquire();
        expect(
          sw.elapsedMilliseconds,
          lessThan(60),
          reason: 'acquire must not wait for renice',
        );
        final r = await s.priorityDone;
        expect(r, isNotNull);
        s.release();
      },
    );

    test('PriorityLevel parsing', () {
      expect(PriorityLevel.parse('idle'), PriorityLevel.idle);
      expect(() => PriorityLevel.parse('high'), throwsFormatException);
    });
  });

  group('describe + overhead', () {
    test('describe() returns the doctor JSON sections', () async {
      final tmp = Directory.systemTemp.createTempSync('gov_desc');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final g = Governor(
        options: GovernorOptions(
          slotsDir: '${tmp.path}/slots',
          changePriority: false,
        ),
        lister: FakeLister(const <ProcSample>[]),
      );
      final held = await g.session(tmp.path);
      await held.acquire();
      final j = await g.describe(tmp.path);
      held.release();
      expect(
        j.keys,
        containsAll(<String>[
          'platform',
          'projectLock',
          'machineSlots',
          'system',
          'analyzers',
          'plan',
          'priority',
          'ownRssMb',
        ]),
      );
      expect((j['projectLock'] as Map)['held'], isTrue);
      expect(
        ((j['machineSlots'] as Map)['slots'] as List).single['held'],
        isTrue,
      );
    });

    test(
        'governor overhead: plan + acquire + release stays well under 50 ms (median of 15 warm runs, no priority change)',
        () async {
      final tmp = Directory.systemTemp.createTempSync('gov_perf');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final times = <int>[];
      for (var i = 0; i < 16; i++) {
        final sw = Stopwatch()..start();
        final g = Governor(
          options: GovernorOptions(
            slotsDir: '${tmp.path}/slots',
            changePriority: false,
          ),
          lister: FakeLister(const <ProcSample>[]),
        );
        final s = await g.session(tmp.path);
        final r = await s.acquire();
        await s.onBatch(BatchStats(elapsed: const Duration(milliseconds: 10)));
        s.release();
        sw.stop();
        expect(r.mayScan, isTrue);
        if (i > 0) times.add(sw.elapsedMilliseconds);
      }
      times.sort();
      final median = times[times.length ~/ 2];
      // ignore: avoid_print
      print('governor overhead median ${median}ms (max ${times.last}ms)');
      expect(median, lessThan(50));
    });
  });
}

class _Boom implements ProcessLister {
  @override
  Future<List<ProcSample>> list() => throw StateError('no ps');
}

class _BoomSampler implements SystemSampler {
  @override
  Future<SystemSample> sample() => throw StateError('nope');
}
