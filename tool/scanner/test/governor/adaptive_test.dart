import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:saropa_scan/src/governor/governor.dart';
import 'package:saropa_scan/src/progress.dart';
import 'package:test/test.dart';

SystemSample sample({
  int cores = 8,
  double? load,
  double? psi,
  int? free = 8000,
}) =>
    SystemSample(
      cores: cores,
      load1: load,
      psiCpu10: psi,
      freeMemMb: free,
      source: 'fake',
    );

void main() {
  group('AdaptiveJobs (pure policy)', () {
    AdaptiveJobs make({
      int cores = 8,
      int? maxMem,
      int? cap,
      int floor = 512,
    }) =>
        AdaptiveJobs(
          AdaptiveConfig(
            maxJobs: AdaptiveConfig.defaultMaxJobs(cores),
            maxMemoryMb: maxMem,
            maxCpuPercent: cap,
            minFreeMemMb: floor,
          ),
          cores: cores,
        );

    test('starts at min(2, cores/2) and respects tiny machines', () {
      expect(make(cores: 8).jobs, 2);
      expect(make(cores: 4).jobs, 2);
      expect(make(cores: 2).jobs, 1);
      expect(make(cores: 1).jobs, 1);
    });

    test('scales up one worker after two quiet readings, up to cores-1', () {
      final a = make(cores: 8);
      expect(a.evaluate(sample(load: 0.2), ownRssMb: 100).jobs, 2); // streak 1
      expect(a.evaluate(sample(load: 0.2), ownRssMb: 100).jobs, 3);
      for (var i = 0; i < 20; i++) {
        a.evaluate(sample(load: 0.2), ownRssMb: 100);
      }
      expect(a.jobs, 7);
    });

    test(
        'drops to 1 when others load the machine (load > 0.7 * cores, own workers excluded)',
        () {
      final a = make(cores: 8);
      // load 7 with our 2 workers running => external 5/8 = 0.625: moderate, not severe
      var d = a.evaluate(sample(load: 7), ownRssMb: 100, ownBusy: 2);
      expect(d.jobs, 1);
      expect(d.reason, contains('moderately busy'));
      // load 9 => external 7/8
      d = make().evaluate(sample(load: 9), ownRssMb: 100, ownBusy: 2);
      expect(d.jobs, 1);
      expect(d.reason, contains('machine busy'));
    });

    test('our own workers do not make us throttle ourselves', () {
      final a = make(cores: 4);
      final d = a.evaluate(
        sample(cores: 4, load: 2.0),
        ownRssMb: 100,
        ownBusy: 2,
      );
      expect(d.reason, isNull);
    });

    test('CPU pressure (PSI) throttles when load is unknown', () {
      final d = make().evaluate(sample(psi: 60), ownRssMb: 100);
      expect(d.jobs, 1);
      expect(d.reason, contains('pressure'));
    });

    test('recovers: busy then idle again scales back up', () {
      final a = make(cores: 8);
      a.evaluate(sample(load: 9), ownRssMb: 100, ownBusy: 2);
      expect(a.jobs, 1);
      a.evaluate(sample(load: 0.1), ownRssMb: 100);
      a.evaluate(sample(load: 0.1), ownRssMb: 100);
      expect(a.jobs, 2);
    });

    test(
      'unknown platform data (no load, no memory): stays at the small default',
      () {
        final a = make(cores: 8);
        for (var i = 0; i < 10; i++) {
          expect(a.evaluate(sample(free: null), ownRssMb: 100).jobs, 2);
        }
      },
    );

    test(
        'memory floor: free memory below floor -> 1 worker; very low -> smaller batches too',
        () {
      final a = make();
      var d = a.evaluate(sample(free: 400), ownRssMb: 100);
      expect(d.jobs, 1);
      expect(d.reason, contains('free memory low'));
      expect(d.batchFactor, 1);
      d = a.evaluate(sample(free: 100), ownRssMb: 100);
      expect(d.batchFactor, 0.5);
      // plenty again and quiet: allowed to grow back (after the streak)
      a.evaluate(sample(load: 0.1, free: 9000), ownRssMb: 100);
      expect(a.evaluate(sample(load: 0.1, free: 9000), ownRssMb: 100).jobs, 2);
    });

    test('memory headroom: near the floor, do not add workers', () {
      final a = make();
      for (var i = 0; i < 6; i++) {
        a.evaluate(sample(load: 0.1, free: 800), ownRssMb: 100); // < 2 * floor
      }
      expect(a.jobs, 2);
    });

    test(
        '--max-memory: over budget -> 1 worker + half batches; far over -> stop, incomplete',
        () {
      final a = make(maxMem: 1000);
      expect(a.evaluate(sample(load: 0.1), ownRssMb: 600).reason, isNull);
      var d = a.evaluate(sample(load: 0.1), ownRssMb: 1100);
      expect((d.jobs, d.batchFactor, d.stop), (1, 0.5, false));
      expect(d.reason, contains('memory budget reached'));
      d = a.evaluate(sample(load: 0.1), ownRssMb: 1400);
      expect(d.stop, isTrue);
      expect(d.reason, contains('results may be incomplete'));
    });

    test('--max-cpu duty cycling: sleep factor approximates the cap', () {
      final a = make(cores: 4, cap: 10); // 10% of 4 cores = 0.4 core
      final d = a.evaluate(sample(cores: 4, load: 0.1), ownRssMb: 100);
      expect(d.jobs, 1);
      // 1 worker = 25% of the machine; cap 10% => duty 0.4 => sleep 1.5x batch time
      expect(d.sleepFactor, closeTo(1.5, 0.01));
      final big = make(
        cores: 4,
        cap: 100,
      ).evaluate(sample(cores: 4, load: 0.1), ownRssMb: 100);
      expect(big.sleepFactor, 0);
      final half = make(
        cores: 8,
        cap: 50,
      ).evaluate(sample(load: 0.1), ownRssMb: 100);
      expect(
        half.sleepFactor,
        0,
      ); // 2 workers = 25% of 8 cores, below the cap: no sleeping
    });

    test('polite mode: 1 worker and sleeps, with the documented reason', () {
      final d = make().evaluate(
        sample(load: 0.1),
        ownRssMb: 100,
        polite: true,
        politeReason: 'throttled because saropa_lints analysis is running',
      );
      expect((d.jobs, d.sleepFactor), (1, 1.0));
      expect(d.reason, contains('saropa_lints analysis is running'));
    });
  });

  group('GovernorSession.onBatch with injected sampler/lister', () {
    Governor gov({
      required List<SystemSample> samples,
      List<ProcSample> procs = const <ProcSample>[],
      int rss = 100,
      GovernorOptions? o,
    }) =>
        Governor(
          sampler: FakeSampler(samples),
          lister: FakeLister(procs),
          rssMb: () => rss,
          priority: PriorityController(runner: (_, __) async => null),
          options: o ?? const GovernorOptions(changePriority: false),
        );

    test(
      'plan(): polite when analyzer busy; reasons, deferMs, jobs 1',
      () async {
        final g = gov(
          samples: <SystemSample>[sample(load: 0.1)],
          procs: <ProcSample>[
            const ProcSample(
              4242,
              'dart language-server --protocol=lsp analysis_server',
              80,
            ),
          ],
          o: const GovernorOptions(
            changePriority: false,
            deferIfBusy: Duration(seconds: 7),
          ),
        );
        final plan = await g.plan('/x');
        expect(plan.polite, isTrue);
        expect(plan.jobs, 1);
        expect(plan.deferMs, 7000);
        expect(
          plan.reasons.join(),
          contains('saropa_lints analysis is running'),
        );
        final json =
            jsonDecode(jsonEncode(plan.toJson())) as Map<String, dynamic>;
        expect(
          json.keys,
          containsAll(<String>['jobs', 'priority', 'deferMs', 'reasons']),
        );
      },
    );

    test(
      'plan(): calm machine -> 2 jobs of 8 cores, no reasons, low priority',
      () async {
        final g = gov(
          samples: <SystemSample>[sample(load: 0.3)],
          o: const GovernorOptions(),
        );
        final plan = await g.plan('/x');
        expect(plan.jobs, 2);
        expect(plan.maxJobs, 7);
        expect(plan.priority, PriorityLevel.low);
        expect(plan.reasons, isEmpty);
        expect(plan.polite, isFalse);
      },
    );

    test(
        'explicit --jobs N is honoured (no adaptive changes), polite sleeps still apply',
        () async {
      final g = gov(
        samples: <SystemSample>[sample(load: 0.1)],
        procs: <ProcSample>[
          const ProcSample(1, 'dart saropa_lints lsp_server', 120),
        ],
        o: const GovernorOptions(changePriority: false, fixedJobs: 3),
      );
      final s = await g.session('/x');
      expect(s.jobs, 3);
      final adv = await s.onBatch(
        BatchStats(elapsed: const Duration(milliseconds: 100)),
      );
      expect(adv.jobs, 3);
      expect(adv.sleepMs, 100);
      expect(
        s.footerLines().join(),
        contains('saropa_lints analysis is running'),
      );
    });

    test(
        'memory budget stop marks the session incomplete and says so in the footer',
        () async {
      final g = gov(
        samples: <SystemSample>[sample(load: 0.1)],
        rss: 2000,
        o: const GovernorOptions(changePriority: false, maxMemoryMb: 1000),
      );
      final s = await g.session('/x');
      final adv = await s.onBatch(
        BatchStats(elapsed: const Duration(milliseconds: 10)),
      );
      expect(adv.stop, isTrue);
      expect(s.incomplete, isTrue);
      expect(s.footerLines().join(), contains('results may be incomplete'));
      expect(s.summary()['incomplete'], isTrue);
    });

    test('throttle event carries reason and jobs', () async {
      final sink = StringBuffer();
      final prog = ProgressReporter(ProgressMode.jsonl, sink)
        ..start(<String>['scan']);
      final g = gov(
        samples: <SystemSample>[sample(load: 20)],
        o: const GovernorOptions(changePriority: false),
      );
      final s = await g.session('/x', progress: prog);
      await s.onBatch(
        BatchStats(elapsed: const Duration(milliseconds: 10), busyWorkers: 2),
      );
      await s.onBatch(
        BatchStats(elapsed: const Duration(milliseconds: 10), busyWorkers: 1),
      ); // same state: no duplicate event
      final events = sink
          .toString()
          .trim()
          .split('\n')
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((e) => e['event'] == 'throttle')
          .toList();
      expect(events, hasLength(1));
      expect(events.single['jobs'], 1);
      expect(events.single['reason'], contains('machine busy'));
    });

    test(
      'lock events appear in the jsonl protocol when waiting and acquiring',
      () async {
        final tmp = Directory.systemTemp.createTempSync('gov_ev');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final sink = StringBuffer();
        final prog = ProgressReporter(ProgressMode.jsonl, sink)
          ..start(<String>['scan']);
        final g = gov(
          samples: <SystemSample>[sample(load: 0.1)],
          o: GovernorOptions(
            changePriority: false,
            maxConcurrentScans: 0,
            lock: LockPolicy.wait,
            pollInterval: const Duration(milliseconds: 30),
            lockTimeout: const Duration(milliseconds: 200),
          ),
        );
        final holder = await g.session(tmp.path);
        expect((await holder.acquire()).mayScan, isTrue);
        final s = await g.session(tmp.path, progress: prog);
        final r = await s.acquire();
        expect(r.status, AcquireStatus.timeout);
        holder.release();
        final states = sink
            .toString()
            .trim()
            .split('\n')
            .map((l) => jsonDecode(l) as Map<String, dynamic>)
            .where((e) => e['event'] == 'lock')
            .map((e) => e['state'])
            .toList();
        expect(states, <Object?>['waiting', 'busy']);
        final s2 = await g.session(tmp.path, progress: prog);
        await s2.acquire();
        s2.release();
        expect(sink.toString(), contains('"state":"acquired"'));
      },
    );
  });

  test(
      'release leaves no .saropa_scan/ directory behind when the session created it (--no-log)',
      () async {
    final tmp = Directory.systemTemp.createTempSync('gov_nolog');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final g = Governor(
      sampler: FakeSampler(<SystemSample>[sample(load: 0.1)]),
      lister: FakeLister(const <ProcSample>[]),
      options: GovernorOptions(
        changePriority: false,
        maxConcurrentScans: 0,
        lock: LockPolicy.wait,
      ),
    );
    final s = await g.session(tmp.path);
    await s.acquire();
    expect(Directory('${tmp.path}/.saropa_scan').existsSync(), isTrue);
    s.release();
    expect(Directory('${tmp.path}/.saropa_scan').existsSync(), isFalse);
  });

  group('WorkerGate', () {
    test(
      'limits concurrent workers to session.jobs and unparks when it grows',
      () async {
        final g = Governor(
          sampler: FakeSampler(<SystemSample>[sample(load: 0.1)]),
          lister: FakeLister(const <ProcSample>[]),
          options: const GovernorOptions(changePriority: false),
        );
        final s = await g.session('/x'); // jobs = 2
        final gate = WorkerGate(s);
        expect(
          [gate.admit(0), gate.admit(1), gate.admit(2), gate.admit(3)],
          <bool>[true, true, false, false],
        );
        expect(gate.done(), <int>[2]); // one finished -> parked worker 2 runs
        expect(gate.busy, 2);
        expect(gate.done(), <int>[3]);
        expect(gate.done(), isEmpty);
      },
    );
  });

  group('flags', () {
    ArgResults parse(List<String> a) {
      final p = ArgParser()..addOption('jobs');
      GovernorOptions.addFlags(p);
      return p.parse(a);
    }

    test('defaults: wait 60s, 1 machine slot, low priority, auto jobs', () {
      final o = GovernorOptions.fromArgs(
        parse(<String>[]),
        env: <String, String>{},
      );
      expect(o.lock, LockPolicy.wait);
      expect(o.effectiveLockTimeout, const Duration(seconds: 60));
      expect(o.maxConcurrentScans, 1);
      expect(o.priority, PriorityLevel.low);
      expect(o.fixedJobs, isNull);
    });

    test('explicit values, attach default timeout, fail is immediate', () {
      final o = GovernorOptions.fromArgs(
        parse(<String>[
          '--lock',
          'attach',
          '--jobs',
          'auto',
          '--max-cpu',
          '30',
          '--max-memory',
          '800',
          '--priority',
          'idle',
          '--no-priority-change',
          '--defer-if-busy',
          '20',
          '--max-concurrent-scans',
          '2',
        ]),
        env: <String, String>{},
      );
      expect(o.effectiveLockTimeout, const Duration(seconds: 120));
      expect(
        (
          o.maxCpuPercent,
          o.maxMemoryMb,
          o.priority,
          o.changePriority,
          o.deferIfBusy.inSeconds,
          o.maxConcurrentScans,
        ),
        (30, 800, PriorityLevel.idle, false, 20, 2),
      );
      expect(
        GovernorOptions.fromArgs(
          parse(<String>['--lock', 'fail']),
          env: <String, String>{},
        ).effectiveLockTimeout,
        Duration.zero,
      );
      expect(
        GovernorOptions.fromArgs(
          parse(<String>['--jobs', '3']),
          env: <String, String>{},
        ).fixedJobs,
        3,
      );
    });

    test('env fallbacks and validation', () {
      final o = GovernorOptions.fromArgs(
        parse(<String>[]),
        env: <String, String>{
          'SAROPA_SCAN_LOCK': 'fail',
          'SAROPA_SCAN_MAX_CONCURRENT': '3',
        },
      );
      expect((o.lock, o.maxConcurrentScans), (LockPolicy.fail, 3));
      expect(
        () => GovernorOptions.fromArgs(
          parse(<String>['--jobs', '0']),
          env: <String, String>{},
        ),
        throwsFormatException,
      );
      expect(
        () => GovernorOptions.fromArgs(
          parse(<String>['--max-cpu', '150']),
          env: <String, String>{},
        ),
        throwsFormatException,
      );
      expect(() => parseJobs('many'), throwsFormatException);
      expect(parseJobs('auto'), isNull);
    });
  });
}
