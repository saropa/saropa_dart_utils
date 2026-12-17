/// Governor facade: plan, session (lock + slot + priority + adaptive jobs), describe.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../progress.dart';
import 'adaptive.dart';
import 'coexist.dart';
import 'lease.dart';
import 'options.dart';
import 'platform.dart';
import 'priority.dart';
import 'progress_events.dart';
import 'sampler.dart';
import '../state_dir.dart';

enum AcquireStatus { acquired, attached, busy, timeout }

class AcquireResult {
  AcquireResult(
    this.status, {
    this.holder,
    this.lastRunPath,
    this.message = '',
    this.notes = const <String>[],
  });

  final AcquireStatus status;
  final LeaseHolder? holder;

  /// For [AcquireStatus.attached]: the finished scan's result file to reuse.
  final String? lastRunPath;
  final String message;

  /// Non-fatal remarks (stale lock recovered, lock dir unusable, ...).
  final List<String> notes;

  /// True when the caller may scan now.
  bool get mayScan => status == AcquireStatus.acquired;

  /// True when the caller should reuse [lastRunPath] instead of scanning.
  bool get attached => status == AcquireStatus.attached;

  /// 0 when scanning or attached, [exitTempFail] otherwise.
  int get exitCode => (mayScan || attached) ? 0 : exitTempFail;
}

class BatchStats {
  BatchStats({
    required this.elapsed,
    this.done = 0,
    this.total = 0,
    this.phase = 'scan',
    this.busyWorkers,
  });

  /// Wall time of the batch that just finished (one worker).
  final Duration elapsed;
  final int done;
  final int total;
  final String phase;
  final int? busyWorkers;
}

class BatchAdvice {
  const BatchAdvice({
    required this.jobs,
    required this.sleepMs,
    this.batchFactor = 1,
    this.stop = false,
    this.reason,
  });

  /// Workers allowed to run now (gate your pool with this).
  final int jobs;

  /// Sleep this long before giving that worker its next batch.
  final int sleepMs;

  /// Scale the batch size by this.
  final double batchFactor;

  /// Stop dispatching; mark the result incomplete.
  final bool stop;
  final String? reason;
}

/// Gate for a fixed pool of worker isolates: at most `session.jobs` run at once.
class WorkerGate {
  WorkerGate(this.session);
  final GovernorSession session;
  int _busy = 0;
  final List<int> _parked = <int>[];

  int get busy => _busy;

  /// Call when a worker wants a batch. True: feed it. False: parked until [done]/[drain] returns its id.
  bool admit(int worker) {
    if (_busy < session.jobs) {
      _busy++;
      return true;
    }
    _parked.add(worker);
    return false;
  }

  /// A worker finished its batch. Returns parked workers that may now be fed.
  List<int> done() {
    if (_busy > 0) _busy--;
    return drain();
  }

  /// Parked workers that fit under the current limit (call after [GovernorSession.onBatch] raised it).
  List<int> drain() {
    final out = <int>[];
    while (_parked.isNotEmpty && _busy < session.jobs) {
      out.add(_parked.removeAt(0));
      _busy++;
    }
    return out;
  }
}

class Governor {
  Governor({
    SystemSampler? sampler,
    ProcessLister? lister,
    PriorityController? priority,
    int Function()? rssMb,
    this.options = const GovernorOptions(),
  })  : sampler = CachedSampler(
          sampler ?? platformSampler(),
          ttl: Platform.isWindows
              ? const Duration(seconds: 5)
              : const Duration(seconds: 1),
        ),
        detector = CoexistenceDetector(
          lister ?? platformLister(),
          busyPercent: options.analyzerBusyPercent,
        ),
        priorityController = priority ?? PriorityController(),
        rssMb = rssMb ?? (() => ProcessInfo.currentRss ~/ (1024 * 1024));

  final GovernorOptions options;
  final SystemSampler sampler;
  final CoexistenceDetector detector;
  final PriorityController priorityController;
  final int Function() rssMb;

  String get slotsDir => options.slotsDir ?? p.join(machineCacheDir(), 'slots');

  AdaptiveConfig _config(int cores) => AdaptiveConfig(
        maxJobs: options.maxJobs ?? AdaptiveConfig.defaultMaxJobs(cores),
        minFreeMemMb: options.minFreeMemoryMb,
        maxMemoryMb: options.maxMemoryMb,
        maxCpuPercent: options.maxCpuPercent,
      );

  /// Cheap plan (one sample, one cached analyzer check): jobs, priority, deferMs, reasons.
  Future<GovernorPlan> plan(String root) async => (await _plan()).$1;

  Future<(GovernorPlan, AdaptiveJobs)> _plan() async {
    final s = await sampler.sample();
    final co = await detector.detect();
    final cfg = _config(s.cores);
    final ad = AdaptiveJobs(cfg, cores: s.cores);
    final d = ad.evaluate(
      s,
      ownRssMb: rssMb(),
      ownBusy: 0,
      polite: co.busy,
      politeReason: co.reason == null
          ? null
          : 'throttled because saropa_lints analysis is running (${co.reason})',
    );
    final fixed = options.fixedJobs;
    final reasons = <String>[
      if (d.reason != null) d.reason!,
      if (fixed != null) 'jobs fixed at $fixed by --jobs',
      if (s.load1 == null && s.freeMemMb == null)
        'no load/memory data on this platform: using fixed small defaults',
    ];
    final plan = GovernorPlan(
      jobs: fixed ?? d.jobs,
      maxJobs: fixed ?? cfg.maxJobs,
      priority:
          options.changePriority ? options.priority : PriorityLevel.normal,
      deferMs: co.busy ? options.deferIfBusy.inMilliseconds : 0,
      reasons: reasons,
      polite: co.busy,
      fixedJobs: fixed != null,
    );
    return (plan, ad);
  }

  /// Creates a session for one scan of [root]. [err] receives human messages; [progress] receives events.
  Future<GovernorSession> session(
    String root, {
    String command = 'scan',
    StringSink? err,
    ProgressReporter? progress,
    String? fingerprint,
  }) async {
    final (plan, ad) = await _plan();
    return GovernorSession._(
      this,
      root,
      command,
      plan,
      ad,
      err,
      progress,
      fingerprint,
    );
  }

  /// Doctor data: locks held, machine slots, load, memory, detected analyzers, chosen plan.
  Future<Map<String, dynamic>> describe(String root) async {
    final s = await sampler.sample();
    final co = await detector.detect(force: true);
    final (plan, _) = await _plan();
    final lock = FileLease(
      p.join(root, stateDirName, 'scan.lock'),
      staleAfter: options.staleAfter,
    ).read();
    final slots = <Map<String, dynamic>>[];
    for (var i = 0; i < options.maxConcurrentScans; i++) {
      final h = FileLease(
        p.join(slotsDir, 'slot-$i.lock'),
        staleAfter: options.staleAfter,
      ).read();
      slots.add(<String, dynamic>{
        'slot': i,
        'held': h != null && !h.stale,
        if (h != null) ...h.toJson(),
      });
    }
    return <String, dynamic>{
      'platform': Platform.operatingSystem,
      'pid': pid,
      'projectLock': <String, dynamic>{
        'path': p.join(root, stateDirName, 'scan.lock'),
        'held': lock != null && !lock.stale,
        if (lock != null) ...lock.toJson(),
      },
      'machineSlots': <String, dynamic>{
        'dir': slotsDir,
        'max': options.maxConcurrentScans,
        'slots': slots,
      },
      'system': s.toJson(),
      'ownRssMb': rssMb(),
      'analyzers': co.toJson(),
      'priority': <String, dynamic>{
        'configured': options.priority.name,
        'changeEnabled': options.changePriority,
        'currentNice': PriorityController.currentNice(),
      },
      'plan': plan.toJson(),
    };
  }
}

class GovernorSession {
  GovernorSession._(
    this.governor,
    this.root,
    this.command,
    this.plan,
    this._adaptive,
    this.err,
    this.progress,
    this.fingerprint,
  );

  final Governor governor;
  final String root;
  final String command;
  final GovernorPlan plan;
  final AdaptiveJobs _adaptive;
  final StringSink? err;
  final ProgressReporter? progress;
  final String? fingerprint;

  GovernorOptions get _o => governor.options;
  late int _jobs = plan.jobs;
  FileLease? _project;
  FileLease? _slot;
  Future<PriorityResult?>? _prio;

  /// Outcome of the priority change once it has completed (null before that, or when disabled).
  PriorityResult? priorityResult;
  final List<String> _notes = <String>[];
  final Set<String> _throttleReasons = <String>{};
  String? _lastKey;
  int _lastRefreshMs = 0;
  final Stopwatch _clock = Stopwatch()..start();
  bool _incomplete = false;
  bool _released = false;
  bool _dirExisted = true;

  /// Whether the shared `.saropa` parent existed before this run: the lock
  /// recreates it, and a `--no-log` run must not leave an empty one behind
  /// (it is only removed when empty, so other tools' data is never touched).
  bool _parentExisted = true;

  /// Workers currently allowed (updated by [onBatch]).
  int get jobs => _jobs;

  /// True when the memory budget forced an early stop: report "results may be incomplete".
  bool get incomplete => _incomplete;

  String get lockPath => p.join(root, stateDirName, 'scan.lock');
  String get lastRunPath => p.join(root, stateDirName, 'last_run.json');

  void _say(String msg) {
    final e = err;
    if (e == null) return;
    if (progress?.mode == ProgressMode.jsonl)
      return; // machine consumers get events instead
    if (progress?.mode == ProgressMode.bar) e.write('\r\x1B[K');
    e.writeln(msg);
  }

  /// Takes the project lock and a machine slot (per policy), lowers priority, honours --defer-if-busy.
  /// Never throws: governor problems degrade to "proceed" with a note.
  Future<AcquireResult> acquire() async {
    if (_o.changePriority && _o.priority != PriorityLevel.normal) {
      // Off the critical path: spawning renice/ionice/powershell costs 50-500 ms. The scan starts
      // immediately; threads created later are caught by workersSpawned()/onBatch().
      _prio = governor.priorityController
          .apply(_o.priority)
          .then((r) => priorityResult = r);
    }
    final notes = <String>[];
    final sw = Stopwatch()..start();
    // Relocate a legacy `.saropa_scan` BEFORE the existence probe, otherwise a
    // migrated dir would look freshly created and be deleted on release.
    migrateLegacyState(root);
    _dirExisted = Directory(p.join(root, stateDirName)).existsSync();
    _parentExisted = Directory(p.join(root, stateParentDirName)).existsSync();

    if (_o.lock != LockPolicy.off) {
      final r = await _acquireProject(notes, sw);
      if (r != null) return r;
    }
    if (_o.maxConcurrentScans > 0) {
      final r = await _acquireSlot(notes, sw);
      if (r != null) {
        _project?.release();
        _project = null;
        return r;
      }
    }
    await _deferIfBusy();
    await _project?.startHeartbeat();
    await _slot?.startHeartbeat();
    _notes.addAll(notes);
    return AcquireResult(AcquireStatus.acquired, notes: notes);
  }

  String _holderText(LeaseHolder h) =>
      'pid ${h.info?.pid ?? '?'}, ${_cmdText(h.info?.command)}started ${h.info?.startedAt.toLocal().toIso8601String().substring(0, 19).replaceFirst('T', ' ') ?? '?'}';

  String _cmdText(String? command) {
    if (command == null || command.isEmpty) return '';
    final c = command.length > 80 ? '${command.substring(0, 77)}...' : command;
    return 'command "$c", ';
  }

  Future<AcquireResult?> _acquireProject(
    List<String> notes,
    Stopwatch sw,
  ) async {
    final lease = FileLease(
      lockPath,
      staleAfter: _o.staleAfter,
      heartbeatEvery: _o.heartbeat,
    );
    final mine = LeaseInfo.mine(command, fingerprint: fingerprint, root: root);
    final timeout = _o.effectiveLockTimeout;
    var announced = false;
    String? lastProgress;
    while (true) {
      LeaseAttempt a;
      try {
        a = lease.tryAcquire(mine);
      } on Object catch (e) {
        notes.add('single-flight lock unavailable ($e); continuing without it');
        progress?.emitLock('unavailable', detail: '$e');
        return null;
      }
      if (a.ok) {
        _project = lease;
        if (a.recovered != null) {
          notes.add('recovered a stale scan lock (${a.recovered})');
          progress?.emitLock('recovered', detail: a.recovered);
        }
        progress?.emitLock('acquired', waitedMs: sw.elapsedMilliseconds);
        return null;
      }
      final h = a.holder!;
      if (_o.lock == LockPolicy.fail) {
        final msg =
            'another scan is running in this project (${_holderText(h)}). Not waiting (--lock fail); retry later or use --lock wait/attach.';
        progress?.emitLock(
          'busy',
          pid: h.info?.pid,
          startedAt: h.info?.startedAt.toIso8601String(),
          detail: 'fail',
        );
        return AcquireResult(AcquireStatus.busy, holder: h, message: msg);
      }
      if (!announced) {
        announced = true;
        final sameWork = _o.lock == LockPolicy.attach &&
            (fingerprint == null || h.info?.fingerprint == fingerprint);
        _say(
          'another scan is running (${_holderText(h)}); ${sameWork ? 'waiting to reuse its result' : 'waiting'}…',
        );
        progress?.emitLock(
          sameWork ? 'attached-waiting' : 'waiting',
          pid: h.info?.pid,
          startedAt: h.info?.startedAt.toIso8601String(),
        );
      }
      final pr = h.progress;
      if (pr != null && pr['done'] != null) {
        final txt = '${pr['phase'] ?? 'scan'} ${pr['done']}/${pr['total']}';
        if (txt != lastProgress && _o.lock == LockPolicy.attach) {
          lastProgress = txt;
          _say('  running scan: $txt');
        }
      }
      if (sw.elapsed >= timeout) {
        final msg =
            'another scan is still running after ${timeout.inSeconds}s (${_holderText(h)}); giving up (exit $exitTempFail).';
        progress?.emitLock(
          'busy',
          pid: h.info?.pid,
          startedAt: h.info?.startedAt.toIso8601String(),
          waitedMs: sw.elapsedMilliseconds,
          detail: 'timeout',
        );
        return AcquireResult(AcquireStatus.timeout, holder: h, message: msg);
      }
      await Future<void>.delayed(_o.pollInterval);
      if (_o.lock == LockPolicy.attach) {
        final cur = lease.read();
        if (cur == null || cur.stale) {
          final reuse = _reusableLastRun(h);
          if (reuse != null) {
            progress?.emitLock(
              'attached',
              pid: h.info?.pid,
              waitedMs: sw.elapsedMilliseconds,
            );
            _say('the other scan finished; reusing its result ($reuse)');
            return AcquireResult(
              AcquireStatus.attached,
              holder: h,
              lastRunPath: reuse,
            );
          }
        }
      }
    }
  }

  /// last_run.json is reusable when it was written after the holder started and the holder ran the same work.
  String? _reusableLastRun(LeaseHolder h) {
    final info = h.info;
    if (info == null) return null;
    if (fingerprint != null && info.fingerprint != fingerprint) return null;
    final f = File(lastRunPath);
    try {
      if (!f.existsSync()) return null;
      if (f.statSync().modified.toUtc().isBefore(
            info.startedAt.subtract(const Duration(seconds: 1)),
          )) return null;
      jsonDecode(f.readAsStringSync()); // must be complete JSON
      return lastRunPath;
    } on Object {
      return null;
    }
  }

  Future<AcquireResult?> _acquireSlot(List<String> notes, Stopwatch sw) async {
    final timeout =
        _o.lock == LockPolicy.fail ? Duration.zero : _o.effectiveLockTimeout;
    var announced = false;
    final mine = LeaseInfo.mine(command, fingerprint: fingerprint, root: root);
    while (true) {
      LeaseHolder? blocker;
      for (var i = 0; i < _o.maxConcurrentScans; i++) {
        final lease = FileLease(
          p.join(governor.slotsDir, 'slot-$i.lock'),
          staleAfter: _o.staleAfter,
          heartbeatEvery: _o.heartbeat,
        );
        try {
          final a = lease.tryAcquire(mine);
          if (a.ok) {
            _slot = lease;
            if (a.recovered != null)
              notes.add('recovered a stale machine slot (${a.recovered})');
            if (announced)
              progress?.emitLock(
                'slot-acquired',
                waitedMs: sw.elapsedMilliseconds,
              );
            return null;
          }
          blocker ??= a.holder;
        } on Object catch (e) {
          notes.add(
            'machine slot directory unusable ($e); continuing without a machine-wide limit',
          );
          return null;
        }
      }
      if (!announced) {
        announced = true;
        _say(
          'another Saropa analysis holds the machine scan slot (${blocker == null ? 'unknown' : _holderText(blocker)}); waiting for a free slot…',
        );
        progress?.emitLock(
          'slot-waiting',
          pid: blocker?.info?.pid,
          startedAt: blocker?.info?.startedAt.toIso8601String(),
        );
      }
      if (sw.elapsed >= timeout) {
        final msg =
            'all ${_o.maxConcurrentScans} machine scan slot(s) are busy${blocker == null ? '' : ' (${_holderText(blocker)})'}; giving up (exit $exitTempFail). Raise --max-concurrent-scans to allow more.';
        progress?.emitLock('busy', pid: blocker?.info?.pid, detail: 'slots');
        return AcquireResult(
          _o.lock == LockPolicy.fail
              ? AcquireStatus.busy
              : AcquireStatus.timeout,
          holder: blocker,
          message: msg,
        );
      }
      await Future<void>.delayed(_o.pollInterval);
    }
  }

  Future<void> _deferIfBusy() async {
    final budget = _o.deferIfBusy;
    if (budget <= Duration.zero) return;
    final sw = Stopwatch()..start();
    var co = await governor.detector.detect(force: true);
    if (co.busy) {
      _say('deferring: ${co.reason}; waiting up to ${budget.inSeconds}s…');
      progress?.emitThrottle('deferring: ${co.reason}', 1);
    }
    while (co.busy && sw.elapsed < budget) {
      await Future<void>.delayed(
        _o.pollInterval < const Duration(seconds: 1)
            ? _o.pollInterval
            : const Duration(seconds: 1),
      );
      co = await governor.detector.detect(force: true);
    }
  }

  /// Per-batch hook: refreshes load/memory/analyzer state and returns what to do next.
  Future<BatchAdvice> onBatch(BatchStats stats) async {
    _project?.setProgress(<String, dynamic>{
      'phase': stats.phase,
      'done': stats.done,
      'total': stats.total,
    });
    final nowMs = _clock.elapsedMilliseconds;
    if (nowMs - _lastRefreshMs > 2000) {
      _lastRefreshMs = nowMs;
      await governor.priorityController
          .refresh(); // threads of freshly spawned isolates
    }
    final s = await governor.sampler.sample();
    final co = await governor.detector.detect();
    final d = _adaptive.evaluate(
      s,
      ownRssMb: governor.rssMb(),
      ownBusy: stats.busyWorkers,
      polite: co.busy,
      politeReason: co.reason == null
          ? null
          : 'throttled because saropa_lints analysis is running (${co.reason})',
    );
    final fixed = _o.fixedJobs;
    _jobs = fixed ?? d.jobs;
    var sleep = (d.sleepFactor * stats.elapsed.inMilliseconds).round();
    if (d.sleepFactor > 0 && sleep < 20) sleep = 20;
    if (d.stop) _incomplete = true;
    final key = '$_jobs|${d.reason}|${sleep > 0}';
    if (key != _lastKey) {
      _lastKey = key;
      if (d.reason != null) {
        _throttleReasons.add(d.reason!);
        progress?.emitThrottle(d.reason!, _jobs, sleepMs: sleep);
      } else if (_throttleReasons.isNotEmpty) {
        progress?.emitThrottle('machine quiet again', _jobs);
      }
    }
    return BatchAdvice(
      jobs: _jobs,
      sleepMs: sleep,
      batchFactor: d.batchFactor,
      stop: d.stop,
      reason: d.reason,
    );
  }

  /// Call right after spawning worker isolates so their threads are lowered too.
  Future<void> workersSpawned() async {
    await _prio;
    await governor.priorityController.refresh();
  }

  /// Lines for the report footer / doctor: why this run was throttled (empty when it was not).
  List<String> footerLines() => <String>[
        ..._throttleReasons,
        if (_incomplete) 'results may be incomplete (memory budget)',
        ..._notes,
      ];

  /// Additive summary for the `done` event / last_run.json: `{"throttled":bool,"incomplete":bool,"reasons":[...]}`.
  Map<String, dynamic> summary() => <String, dynamic>{
        'throttled': _throttleReasons.isNotEmpty,
        'incomplete': _incomplete,
        'reasons': footerLines(),
        'jobs': _jobs,
      };

  /// Releases lock and slot; idempotent. Always call from `finally`.
  void release() {
    if (_released) return;
    _released = true;
    _project?.release();
    _slot?.release();
    _project = null;
    _slot = null;
    if (!_dirExisted) {
      try {
        Directory(p.join(root, stateDirName))
            .deleteSync(); // non-recursive: only if we left it empty (--no-log)
      } on Object {
        // not empty or already gone
      }
      if (!_parentExisted) {
        try {
          Directory(p.join(root, stateParentDirName))
              .deleteSync(); // non-recursive: only when nothing else lives there
        } on Object {
          // other tools' data present or already gone
        }
      }
    }
  }

  /// Completes when the (asynchronous) priority change has finished; for tests and doctor.
  Future<PriorityResult?> get priorityDone async =>
      _prio == null ? null : await _prio;
}
