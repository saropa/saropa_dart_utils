import 'dart:async';
// dart:developer log replaces debugPrint: it passes the error and stack trace
// as structured fields instead of printing them as text to stdout.
import 'dart:developer' show log;
// Why and when to remove the avoid_stack_trace_in_production ignores below:
// see the note at the top of lib/json/json_utils.dart.

import 'package:saropa_dart_utils/async/async_semaphore_utils.dart' show AsyncAction;

/// Async More: race, allSettled, retry N times. Roadmap #346-348.
/// Audited: 2026-06-12 11:26 EDT
Future<T> race<T>(List<Future<T>> futures) => Future.any(futures);

/// Attempts all [futures] and returns results
/// (values or error+stackTrace pairs).
/// Audited: 2026-06-12 11:26 EDT
Future<List<Object?>> allSettled<T>(
  List<Future<T>> futures,
) async {
  final List<Object?> results = List<Object?>.filled(futures.length, null);

  for (final (i, future) in futures.indexed) {
    try {
      final value = await future;

      results[i] = value;
    } on Object catch (e, st) {
      // Structured log instead of debugPrint, so the stack trace is not printed
      // to stdout. Error + stack are also returned to the caller in results.
      // ignore: saropa_lints/avoid_stack_trace_in_production -- false positive: dart:developer log() is not user-visible
      log('allSettled: future $i failed', error: e, stackTrace: st);
      results[i] = <Object>[e, st];
    }
  }

  return results;
}

/// Retries [fn] up to [times] attempts;
/// rethrows on final failure.
/// Audited: 2026-06-12 11:26 EDT
Future<T> retryTimes<T>(
  AsyncAction<T> fn,
  int times,
) async {
  // At least one attempt: a non-positive `times` would otherwise rethrow on the
  // first failure (0 retries) yet still run fn once — clamp so the count is sane.
  final int maxAttempts = times < 1 ? 1 : times;
  int attempts = 0;

  while (true) {
    try {
      return await fn();
    } on Object catch (e, st) {
      attempts++;
      if (attempts >= maxAttempts) {
        // Structured log instead of debugPrint, so the stack trace is not printed
        // to stdout. The error is rethrown to the caller below.
        // ignore: saropa_lints/avoid_stack_trace_in_production -- false positive: dart:developer log() is not user-visible
        log('retryTimes failed after $times', error: e, stackTrace: st);
        rethrow;
      }
    }
  }
}
