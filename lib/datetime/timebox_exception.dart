/// Timebox: run within time budget — roadmap #618.
library;

import 'dart:async' show Completer, Future, FutureExtensions, Timer;
import 'dart:developer' as developer;

const String _kTimeboxExceeded = 'Timebox exceeded';

/// Runs [fn]; if not completed in [timeout], returns [onTimeout] result (or throws).
/// Audited: 2026-06-12 11:26 EDT
Future<T> timebox<T>(Future<T> Function() fn, Duration timeout, {T? onTimeout}) async {
  // Race fn() against a timer via a single Completer: whichever finishes first
  // wins, and the isCompleted guards make the loser a no-op (a Completer can be
  // completed only once).
  final Completer<T> c = Completer<T>();
  // Nothing listens to c.future until fn() finishes, so an error completed
  // before then (timer expiry, or fn throwing) would also surface as an
  // unhandled zone error. ignore() marks it handled; the later await and
  // rethrow still deliver the error to the caller.
  // ignore: saropa_lints/avoid_future_ignore -- c.future is awaited below and fn errors are rethrown
  c.future.ignore();
  Timer? t;
  t = Timer(timeout, () {
    // Timer fired first: settle with the fallback if one was given, else fail.
    if (!c.isCompleted) {
      if (onTimeout != null) {
        c.complete(onTimeout);
      } else {
        c.completeError(TimeboxException(_kTimeboxExceeded), StackTrace.current);
      }
    }
  });
  try {
    final T result = await fn();
    if (!c.isCompleted) c.complete(result);
    return await c.future;
  } on Object catch (e, st) {
    developer.log('Timebox caught error', name: 'timebox', error: e);
    if (!c.isCompleted) c.completeError(e, st);
    rethrow;
  } finally {
    t.cancel();
  }
}

/// Thrown when [timebox] exceeds the allowed duration and no [onTimeout] was provided.
class TimeboxException implements Exception {
  /// Creates the exception with a [message] describing the timeout.
  /// Audited: 2026-06-12 11:26 EDT
  TimeboxException(String message) : _message = message;
  final String _message;

  /// Description of the timeout.
  /// Audited: 2026-06-12 11:26 EDT
  String get message => _message;

  @override
  String toString() => 'TimeboxException($_message)';
}
