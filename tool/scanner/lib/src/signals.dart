/// Cross-platform wiring for "please stop" process signals.
library;

import 'dart:async';
import 'dart:io';

/// The signals that can be watched on a host.
///
/// Dart on Windows cannot watch SIGTERM: `watch()` returns a stream that fails
/// with `SignalException` (errno 50) once listened to, so it must not be asked
/// for there. Windows has no SIGTERM to deliver anyway; Ctrl+C arrives as
/// SIGINT. Other platforms keep both for graceful shutdown.
List<ProcessSignal> stopSignals({required bool isWindows}) => <ProcessSignal>[
      ProcessSignal.sigint,
      if (!isWindows) ProcessSignal.sigterm,
    ];

/// Calls [onStop] with the signal name (`SIGINT` / `SIGTERM`) when the process
/// is asked to stop. The caller cancels the returned subscriptions.
///
/// [watch] and [isWindows] exist so tests can emulate another host.
List<StreamSubscription<ProcessSignal>> watchStopSignals(
  void Function(String reason) onStop, {
  bool? isWindows,
  Stream<ProcessSignal> Function(ProcessSignal)? watch,
}) {
  final Stream<ProcessSignal> Function(ProcessSignal) open =
      watch ?? (ProcessSignal s) => s.watch();
  final List<StreamSubscription<ProcessSignal>> subs =
      <StreamSubscription<ProcessSignal>>[];
  for (final ProcessSignal sig
      in stopSignals(isWindows: isWindows ?? Platform.isWindows)) {
    final String reason = sig == ProcessSignal.sigint ? 'SIGINT' : 'SIGTERM';
    try {
      subs.add(
        open(sig).listen(
          (_) => onStop(reason),
          // Registration failures arrive as stream errors, which a try/catch
          // around listen() never sees; unhandled they abort the whole run.
          // Losing graceful shutdown is preferable to losing the command.
          onError: (Object _) {},
        ),
      );
    } on Object {
      // Some hosts reject the signal synchronously from watch() instead.
    }
  }
  return subs;
}
