/// Progress reporting (contract v2) and cooperative cancellation.
///
/// `jsonl` mode writes one JSON object per line to the sink (stderr in the
/// CLI). `bar` mode draws a single updating line for TTYs. `none` is silent.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Cooperative cancellation flag shared by the engines.
class CancelToken {
  String? _reason;
  final Completer<void> _c = Completer<void>();

  bool get isCancelled => _reason != null;

  /// Why it was cancelled (e.g. `SIGTERM`), or null.
  String? get reason => _reason;

  /// Completes when cancelled.
  Future<void> get whenCancelled => _c.future;

  void cancel([String reason = 'cancelled']) {
    if (_reason != null) return;
    _reason = reason;
    _c.complete();
  }
}

enum ProgressMode { none, jsonl, bar }

/// Emits `start` / `progress` / `done` / `error` events.
class ProgressReporter {
  ProgressReporter(
    this.mode,
    this.sink, {
    this.minInterval = const Duration(milliseconds: 100),
    this.barWidth = 24,
  });

  /// Silent reporter.
  ProgressReporter.none() : this(ProgressMode.none, StringBuffer());

  final ProgressMode mode;
  final StringSink sink;
  final Duration minInterval;
  final int barWidth;

  final Stopwatch _total = Stopwatch();
  final Stopwatch _phase = Stopwatch();
  int _lastEmitMs = -1 << 30;
  int _lastDone = 0;
  String? _phaseName;
  bool _barDirty = false;
  bool _finished = false;

  bool get enabled => mode != ProgressMode.none;

  int get elapsedMs => _total.elapsedMilliseconds;

  void _event(Map<String, dynamic> e) {
    sink.writeln(jsonEncode(e));
  }

  void start(List<String> phases, {int? files}) {
    _total
      ..reset()
      ..start();
    if (mode == ProgressMode.jsonl) {
      _event(<String, dynamic>{
        'event': 'start',
        'phases': phases,
        if (files != null) 'files': files,
      });
    }
  }

  /// Begins [phase]; resets the per-phase rate used for the ETA.
  void beginPhase(String phase, {int? total}) {
    _phaseName = phase;
    _phase
      ..reset()
      ..start();
    _lastDone = 0;
    _lastEmitMs = -1 << 30;
    if (total != null) advance(phase, 0, total, force: true);
  }

  /// Reports progress. Throttled to [minInterval] unless [force] or the phase is complete.
  /// `done` never decreases within a phase.
  void advance(
    String phase,
    int done,
    int total, {
    String? file,
    int cached = 0,
    bool force = false,
  }) {
    if (!enabled) return;
    if (_phaseName != phase) beginPhase(phase);
    if (done < _lastDone) done = _lastDone;
    _lastDone = done;
    final now = _total.elapsedMilliseconds;
    final complete = total > 0 && done >= total;
    if (!force && !complete && now - _lastEmitMs < minInterval.inMilliseconds)
      return;
    _lastEmitMs = now;
    final phaseMs = _phase.elapsedMilliseconds;
    final eta = done > 0 && total > done
        ? ((total - done) * phaseMs / done).round()
        : (complete ? 0 : null);
    if (mode == ProgressMode.jsonl) {
      _event(<String, dynamic>{
        'event': 'progress',
        'phase': phase,
        'done': done,
        'total': total,
        if (file != null) 'file': file,
        'elapsedMs': now,
        'etaMs': eta,
        'cached': cached,
      });
    } else {
      _drawBar(phase, done, total, eta, file);
    }
  }

  void _drawBar(String phase, int done, int total, int? eta, String? file) {
    final frac = total <= 0 ? 0.0 : (done / total).clamp(0.0, 1.0);
    final filled = (frac * barWidth).round();
    final bar = '${'#' * filled}${'.' * (barWidth - filled)}';
    final etaS = eta == null ? '' : ' eta ${(eta / 1000).toStringAsFixed(0)}s';
    var f = file ?? '';
    if (f.length > 40) f = '...${f.substring(f.length - 37)}';
    sink.write('\r\x1B[K$phase [$bar] $done/$total$etaS $f');
    _barDirty = true;
  }

  void _clearBar() {
    if (_barDirty) {
      sink.write('\r\x1B[K');
      _barDirty = false;
    }
  }

  /// Final event. Safe to call once; later calls are ignored.
  void done(Map<String, dynamic> summary) {
    if (_finished) return;
    _finished = true;
    if (mode == ProgressMode.jsonl) {
      _event(<String, dynamic>{
        'event': 'done',
        'summary': summary,
        'elapsedMs': _total.elapsedMilliseconds,
      });
    } else if (mode == ProgressMode.bar) {
      _clearBar();
    }
  }

  void error(String message) {
    if (_finished) return;
    _finished = true;
    if (mode == ProgressMode.jsonl) {
      _event(<String, dynamic>{
        'event': 'error',
        'message': message,
        'elapsedMs': _total.elapsedMilliseconds,
      });
    } else if (mode == ProgressMode.bar) {
      _clearBar();
    }
  }
}

/// Resolves `--progress` (`auto|jsonl|bar|none`) for [err].
ProgressReporter progressFor(String? flag, StringSink err) {
  final f = flag ?? 'auto';
  switch (f) {
    case 'jsonl':
      return ProgressReporter(ProgressMode.jsonl, err);
    case 'bar':
      return ProgressReporter(ProgressMode.bar, err);
    case 'none':
      return ProgressReporter.none();
    default:
      final tty =
          identical(err, stderr) &&
          stderr.hasTerminal &&
          stderr.supportsAnsiEscapes;
      return tty
          ? ProgressReporter(ProgressMode.bar, err)
          : ProgressReporter.none();
  }
}
