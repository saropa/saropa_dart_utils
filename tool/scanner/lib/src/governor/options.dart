/// Governor options, CLI flags and the plan type.
library;

import 'dart:io';

import 'package:args/args.dart';

import 'priority.dart';

/// Exit code for "another scan holds the lock / no machine slot" (EX_TEMPFAIL).
const int exitTempFail = 75;

/// What to do when another scan already runs in the same project.
enum LockPolicy {
  /// Wait (bounded by the lock timeout), then fail with exit 75.
  wait,

  /// Fail immediately with exit 75.
  fail,

  /// Wait for the running scan, then reuse its `.saropa_scan/last_run.json` instead of scanning again.
  attach,

  /// No single-flight lock (escape hatch; machine slots still apply unless max is 0).
  off;

  static LockPolicy parse(String s) => LockPolicy.values.firstWhere(
        (l) => l.name == s,
        orElse: () => throw FormatException(
          '--lock must be wait, fail, attach or off, got "$s"',
        ),
      );
}

/// Parses `--jobs`: null means `auto` (adaptive), a positive int means fixed.
int? parseJobs(String? v) {
  if (v == null || v == 'auto') return null;
  final n = int.tryParse(v);
  if (n == null || n < 1)
    throw FormatException(
      '--jobs must be "auto" or a positive integer, got "$v"',
    );
  return n;
}

class GovernorOptions {
  const GovernorOptions({
    this.lock = LockPolicy.wait,
    this.lockTimeout,
    this.maxConcurrentScans = 1,
    this.priority = PriorityLevel.low,
    this.changePriority = true,
    this.fixedJobs,
    this.maxCpuPercent,
    this.maxMemoryMb,
    this.minFreeMemoryMb = 512,
    this.deferIfBusy = Duration.zero,
    this.analyzerBusyPercent = 50,
    this.pollInterval = const Duration(milliseconds: 500),
    this.heartbeat = const Duration(seconds: 3),
    this.staleAfter = const Duration(seconds: 30),
    this.slotsDir,
    this.maxJobs,
  });

  factory GovernorOptions.fromArgs(ArgResults res, {Map<String, String>? env}) {
    final e = env ?? Platform.environment;
    String? opt(String n) => res.options.contains(n) ? res[n] as String? : null;
    bool flag(String n) => res.options.contains(n) && res[n] == true;
    int? intOpt(String n, {int min = 0}) {
      final v = opt(n);
      if (v == null) return null;
      final i = int.tryParse(v);
      if (i == null || i < min)
        throw FormatException('--$n must be an integer >= $min, got "$v"');
      return i;
    }

    final lockS = opt('lock') ?? e['SAROPA_SCAN_LOCK'];
    final prioS = opt('priority') ?? e['SAROPA_SCAN_PRIORITY'];
    final maxC = intOpt('max-concurrent-scans') ??
        int.tryParse(e['SAROPA_SCAN_MAX_CONCURRENT'] ?? '') ??
        1;
    final lt = intOpt('lock-timeout');
    final maxCpu = intOpt('max-cpu', min: 1);
    if (maxCpu != null && maxCpu > 100)
      throw FormatException('--max-cpu must be 1..100, got "$maxCpu"');
    return GovernorOptions(
      lock: lockS == null ? LockPolicy.wait : LockPolicy.parse(lockS),
      lockTimeout: lt == null ? null : Duration(seconds: lt),
      maxConcurrentScans: maxC,
      priority: prioS == null ? PriorityLevel.low : PriorityLevel.parse(prioS),
      changePriority: !flag('no-priority-change'),
      fixedJobs: parseJobs(opt('jobs')),
      maxCpuPercent: maxCpu,
      maxMemoryMb: intOpt('max-memory', min: 64),
      minFreeMemoryMb: intOpt('min-free-memory') ?? 512,
      deferIfBusy: Duration(seconds: intOpt('defer-if-busy') ?? 0),
    );
  }

  /// Adds the governor flags to [p]. `--jobs` stays owned by the CLI: it must accept `auto`
  /// (see [parseJobs]) and default to `auto`.
  static void addFlags(ArgParser p) {
    p
      ..addOption(
        'lock',
        allowed: <String>['wait', 'fail', 'attach', 'off'],
        help:
            'Another scan in this project: wait (default, 60s then exit 75), fail (exit 75), attach (reuse its result), off',
      )
      ..addOption(
        'lock-timeout',
        help: 'Seconds to wait for another scan (default 60; attach 120)',
      )
      ..addOption(
        'max-concurrent-scans',
        help:
            'Scans allowed at once on this machine across all projects (default 1)',
      )
      ..addOption(
        'priority',
        allowed: <String>['normal', 'low', 'idle'],
        help: 'Process priority (default low)',
      )
      ..addFlag(
        'no-priority-change',
        negatable: false,
        help: 'Leave process priority alone',
      )
      ..addOption(
        'max-cpu',
        help: 'Best-effort CPU cap, percent of the whole machine',
      )
      ..addOption(
        'max-memory',
        help:
            'Memory budget for this scan in MB (reduces workers/batches, may stop early)',
      )
      ..addOption(
        'min-free-memory',
        help:
            'Run a single worker when free memory is below this many MB (default 512)',
      )
      ..addOption(
        'defer-if-busy',
        help:
            'Wait up to N seconds for a busy Dart analysis / saropa_lints to calm down, then run at a reduced rate',
      );
  }

  final LockPolicy lock;

  /// null = policy default (wait 60 s, attach 120 s, fail 0).
  final Duration? lockTimeout;
  final int maxConcurrentScans;
  final PriorityLevel priority;
  final bool changePriority;

  /// Explicit `--jobs N` (null = auto/adaptive).
  final int? fixedJobs;
  final int? maxCpuPercent;
  final int? maxMemoryMb;
  final int minFreeMemoryMb;
  final Duration deferIfBusy;

  /// Combined analyzer CPU (percent of a core) above which polite mode starts.
  final double analyzerBusyPercent;
  final Duration pollInterval;
  final Duration heartbeat;
  final Duration staleAfter;

  /// Override of the machine slot directory (tests, SAROPA_SCAN_CACHE_DIR otherwise).
  final String? slotsDir;

  /// Override of the worker ceiling.
  final int? maxJobs;

  Duration get effectiveLockTimeout =>
      lockTimeout ??
      switch (lock) {
        LockPolicy.fail => Duration.zero,
        LockPolicy.attach => const Duration(seconds: 120),
        _ => const Duration(seconds: 60),
      };

  GovernorOptions copyWith({
    LockPolicy? lock,
    Duration? lockTimeout,
    int? maxConcurrentScans,
    String? slotsDir,
    int? fixedJobs,
    Duration? pollInterval,
    Duration? deferIfBusy,
    int? maxMemoryMb,
    int? maxCpuPercent,
    PriorityLevel? priority,
  }) =>
      GovernorOptions(
        lock: lock ?? this.lock,
        lockTimeout: lockTimeout ?? this.lockTimeout,
        maxConcurrentScans: maxConcurrentScans ?? this.maxConcurrentScans,
        priority: priority ?? this.priority,
        changePriority: changePriority,
        fixedJobs: fixedJobs ?? this.fixedJobs,
        maxCpuPercent: maxCpuPercent ?? this.maxCpuPercent,
        maxMemoryMb: maxMemoryMb ?? this.maxMemoryMb,
        minFreeMemoryMb: minFreeMemoryMb,
        deferIfBusy: deferIfBusy ?? this.deferIfBusy,
        analyzerBusyPercent: analyzerBusyPercent,
        pollInterval: pollInterval ?? this.pollInterval,
        heartbeat: heartbeat,
        staleAfter: staleAfter,
        slotsDir: slotsDir ?? this.slotsDir,
        maxJobs: maxJobs,
      );
}

/// What the governor intends to do for a scan of one project.
class GovernorPlan {
  GovernorPlan({
    required this.jobs,
    required this.maxJobs,
    required this.priority,
    required this.deferMs,
    required this.reasons,
    required this.polite,
    required this.fixedJobs,
  });

  /// Workers to start with.
  final int jobs;

  /// Ceiling the pool should be sized for (spawn this many workers, gate them with [WorkerGate]).
  final int maxJobs;
  final PriorityLevel priority;

  /// Recommended pre-start wait in ms (analyzer busy and --defer-if-busy given).
  final int deferMs;
  final List<String> reasons;
  final bool polite;
  final bool fixedJobs;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'jobs': jobs,
        'maxJobs': maxJobs,
        'priority': priority.name,
        'deferMs': deferMs,
        'polite': polite,
        'fixedJobs': fixedJobs,
        'reasons': reasons,
      };
}
