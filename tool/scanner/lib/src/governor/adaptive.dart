/// Pure adaptive-parallelism policy: no I/O, fully deterministic given its inputs.
library;

import 'sampler.dart';

/// Tunables (all with conservative defaults).
class AdaptiveConfig {
  const AdaptiveConfig({
    required this.maxJobs,
    this.minFreeMemMb = 512,
    this.maxMemoryMb,
    this.maxCpuPercent,
    this.loadHigh = 0.7,
    this.loadMid = 0.5,
    this.loadLow = 0.3,
    this.psiDown = 25,
    this.psiUp = 5,
    this.upStreak = 2,
    this.politeSleepFactor = 1.0,
  });

  /// Ceiling for workers (default: cores - 1, at most 8).
  final int maxJobs;

  /// Free memory below which we run a single worker.
  final int minFreeMemMb;

  /// Our own RSS budget (null = unlimited).
  final int? maxMemoryMb;

  /// Best-effort CPU cap as percent of the whole machine (null = none).
  final int? maxCpuPercent;
  final double loadHigh;
  final double loadMid;
  final double loadLow;
  final double psiDown;
  final double psiUp;

  /// Consecutive idle readings required before adding a worker.
  final int upStreak;

  /// Extra sleep as a multiple of the batch time while polite.
  final double politeSleepFactor;

  static int defaultMaxJobs(int cores) => (cores - 1).clamp(1, 8);
}

/// What the scanner should do for the next batch.
class JobsDecision {
  const JobsDecision({
    required this.jobs,
    this.reason,
    this.sleepFactor = 0,
    this.batchFactor = 1,
    this.stop = false,
  });

  /// Workers allowed to run.
  final int jobs;

  /// Why we are below the ceiling (null = unthrottled).
  final String? reason;

  /// Sleep before dispatching the next batch to a worker = sleepFactor * its last batch time.
  final double sleepFactor;

  /// Multiply the batch size by this (1 = unchanged, 0.5 = half).
  final double batchFactor;

  /// Memory budget exceeded badly: stop dispatching and report "results may be incomplete".
  final bool stop;
}

class AdaptiveJobs {
  AdaptiveJobs(this.cfg, {required int cores})
    : _jobs = initialJobs(cores, cfg.maxJobs);

  final AdaptiveConfig cfg;
  int _jobs;
  int _idleStreak = 0;

  int get jobs => _jobs;

  /// Start at min(2, cores / 2), at least 1, never above the ceiling.
  static int initialJobs(int cores, int maxJobs) =>
      (cores ~/ 2).clamp(1, 2).clamp(1, maxJobs);

  /// [ownRssMb] is this process's RSS; [ownBusy] is how many of our workers were running.
  JobsDecision evaluate(
    SystemSample s, {
    required int ownRssMb,
    int? ownBusy,
    bool polite = false,
    String? politeReason,
  }) {
    final cores = s.cores < 1 ? 1 : s.cores;
    final own = (ownBusy ?? _jobs).toDouble();
    var target = _jobs;
    String? reason;
    var sleep = 0.0;
    var batch = 1.0;
    var stop = false;
    var holdUp = false;

    // 1. Memory: ours, then the machine's.
    final maxMem = cfg.maxMemoryMb;
    if (maxMem != null) {
      if (ownRssMb > maxMem * 1.25) {
        stop = true;
        target = 1;
        batch = 0.25;
        reason =
            'memory budget exceeded (${ownRssMb}MB > ${maxMem}MB): stopping early, results may be incomplete';
      } else if (ownRssMb > maxMem) {
        target = 1;
        batch = 0.5;
        reason =
            'memory budget reached (${ownRssMb}MB of ${maxMem}MB): single worker, smaller batches';
      } else if (ownRssMb > maxMem * 0.85) {
        holdUp = true;
      }
    }
    final free = s.freeMemMb;
    if (free != null && reason == null) {
      if (free < cfg.minFreeMemMb ~/ 2) {
        target = 1;
        batch = 0.5;
        reason =
            'free memory very low (${free}MB < ${cfg.minFreeMemMb ~/ 2}MB): single worker, smaller batches';
      } else if (free < cfg.minFreeMemMb) {
        target = 1;
        reason =
            'free memory low (${free}MB < ${cfg.minFreeMemMb}MB): single worker';
      } else if (free < cfg.minFreeMemMb * 2) {
        holdUp = true;
      }
    }

    // 2. CPU: other load = load average minus our own runnable workers.
    if (reason == null) {
      final load = s.load1;
      final ext = load == null
          ? null
          : (load - own).clamp(0, double.infinity) / cores;
      final psi = s.psiCpu10;
      if (ext != null && ext > cfg.loadHigh) {
        target = 1;
        reason =
            'machine busy (load ${load!.toStringAsFixed(1)} on $cores cores): single worker';
      } else if (psi != null && psi > cfg.psiDown * 2) {
        target = 1;
        reason = 'CPU pressure ${psi.toStringAsFixed(0)}%: single worker';
      } else if ((ext != null && ext > cfg.loadMid) ||
          (psi != null && psi > cfg.psiDown)) {
        target = (_jobs - 1).clamp(1, cfg.maxJobs);
        if (target < _jobs)
          reason =
              'machine moderately busy: reducing to $target worker${target == 1 ? '' : 's'}';
      }
    }

    // 3. Scale up only after a quiet streak and with memory headroom.
    if (reason == null) {
      final load = s.load1;
      final ext = load == null
          ? null
          : (load - own).clamp(0, double.infinity) / cores;
      final quiet =
          (ext == null || ext < cfg.loadLow) &&
          (s.psiCpu10 == null || s.psiCpu10! < cfg.psiUp);
      final known = ext != null || s.psiCpu10 != null;
      if (quiet && known && !holdUp) {
        if (++_idleStreak >= cfg.upStreak && target < cfg.maxJobs) {
          target++;
          _idleStreak = 0;
        }
      } else {
        _idleStreak = 0;
      }
    } else {
      _idleStreak = 0;
    }

    // 4. Polite mode (analyzer busy) and explicit CPU cap.
    if (polite) {
      target = 1;
      sleep = cfg.politeSleepFactor;
      reason =
          politeReason ?? 'throttled because saropa_lints analysis is running';
    }
    final cap = cfg.maxCpuPercent;
    if (cap != null && cap < 100) {
      final fraction = cap / 100.0;
      final cpuJobs = (fraction * cores).floor().clamp(1, cfg.maxJobs);
      final before = target;
      if (target > cpuJobs) target = cpuJobs;
      final util = target / cores;
      final duty = (fraction / util).clamp(0.05, 1.0);
      final capSleep = 1 / duty - 1;
      if (capSleep > sleep) sleep = capSleep;
      if (reason == null && (capSleep > 0.001 || target < before))
        reason =
            'capped at $cap% CPU ($target worker${target == 1 ? '' : 's'}, duty ${(duty * 100).round()}%)';
    }
    target = target.clamp(1, cfg.maxJobs);
    _jobs = target;
    return JobsDecision(
      jobs: target,
      reason: reason,
      sleepFactor: sleep,
      batchFactor: batch,
      stop: stop,
    );
  }
}
