/// Additive jsonl events for the progress protocol: `throttle` and `lock`.
library;

import 'dart:convert';

import '../progress.dart';

extension GovernorProgressEvents on ProgressReporter {
  /// `{"event":"throttle","reason":...,"jobs":n,"sleepMs":m}`. jsonl mode only.
  void emitThrottle(String reason, int jobs, {int sleepMs = 0}) {
    if (mode != ProgressMode.jsonl) return;
    sink.writeln(
      jsonEncode(<String, dynamic>{
        'event': 'throttle',
        'reason': reason,
        'jobs': jobs,
        if (sleepMs > 0) 'sleepMs': sleepMs,
        'elapsedMs': elapsedMs,
      }),
    );
  }

  /// `{"event":"lock","state":"waiting|acquired|attached|busy|slot-waiting|slot-acquired|recovered|unavailable", ...}`.
  void emitLock(
    String state, {
    int? pid,
    String? startedAt,
    int? waitedMs,
    String? detail,
  }) {
    if (mode != ProgressMode.jsonl) return;
    sink.writeln(
      jsonEncode(<String, dynamic>{
        'event': 'lock',
        'state': state,
        if (pid != null) 'pid': pid,
        if (startedAt != null) 'startedAt': startedAt,
        if (waitedMs != null) 'waitedMs': waitedMs,
        if (detail != null) 'detail': detail,
        'elapsedMs': elapsedMs,
      }),
    );
  }
}
