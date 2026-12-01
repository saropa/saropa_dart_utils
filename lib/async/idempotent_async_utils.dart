/// Idempotent async wrapper (deduplicate concurrent calls by key) — roadmap #668.
library;

import 'dart:async' show unawaited;

/// Deduplicates in-flight calls: same [key] reuses the same future until it completes.
class IdempotentAsyncUtils {
  final Map<Object, Future<Object?>> _inFlight = <Object, Future<Object?>>{};

  /// Runs [fn] for [key]; concurrent calls with the same key share one future.
  /// Audited: 2026-06-12 11:26 EDT
  Future<T> run<T>(Object key, Future<T> Function() fn) {
    final v = _inFlight[key];
    // The map erases each entry to Future<Object?>; this null check plus downcast
    // recovers the caller's T. It is not a sync-versus-async branch.
    // ignore: saropa_lints/is_future -- v is statically Future<Object?>?, so the test only narrows the generic type argument
    if (v is Future<T>) return v;
    final Future<T> f = fn();
    _inFlight[key] = f;
    unawaited(f.whenComplete(() => _inFlight.remove(key)));
    return f;
  }

  @override
  String toString() => 'IdempotentAsyncUtils(inFlight: ${_inFlight.length})';
}
