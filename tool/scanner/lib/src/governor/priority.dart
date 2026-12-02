/// Best-effort lowering of this process's CPU/IO priority. Never throws, never fails a scan.
library;

import 'dart:async';
import 'dart:io';

import 'platform.dart';

enum PriorityLevel {
  normal,
  low,
  idle;

  static PriorityLevel parse(String s) => PriorityLevel.values.firstWhere(
        (l) => l.name == s,
        orElse: () => throw FormatException(
          '--priority must be normal, low or idle, got "$s"',
        ),
      );

  /// Unix nice value for this level.
  int get nice => switch (this) {
        PriorityLevel.normal => 0,
        PriorityLevel.low => 10,
        PriorityLevel.idle => 19,
      };
}

/// What happened when applying a level.
class PriorityResult {
  PriorityResult(this.level, this.applied, this.detail);
  final PriorityLevel level;
  final bool applied;
  final String detail;
  Map<String, dynamic> toJson() => <String, dynamic>{
        'level': level.name,
        'applied': applied,
        'detail': detail,
      };
}

/// Runs an OS tool; injectable so tests can observe the commands.
typedef ToolRunner = Future<QuietResult?> Function(
  String exe,
  List<String> args,
);

class PriorityController {
  PriorityController({ToolRunner? runner})
      : _run = runner ?? ((e, a) => runQuiet(e, a));

  final ToolRunner _run;
  final Set<int> _done = <int>{};
  PriorityLevel _level = PriorityLevel.normal;

  /// Linux nice is per thread: lowering only the main thread leaves isolate threads
  /// (created by the VM) at the old value, so we renice every thread of this process
  /// and call [refresh] when workers spawn.
  Future<PriorityResult> apply(PriorityLevel level) async {
    _level = level;
    if (level == PriorityLevel.normal)
      return PriorityResult(
        level,
        false,
        'normal priority requested; unchanged',
      );
    try {
      if (Platform.isLinux) return await _linux(level);
      if (Platform.isMacOS) return await _mac(level);
      if (Platform.isWindows) return await _windows(level);
      return PriorityResult(level, false, 'unsupported platform');
    } on Object catch (e) {
      return PriorityResult(level, false, 'failed: $e');
    }
  }

  /// Re-applies to threads created since the last call (new isolates). Cheap when nothing is new.
  Future<void> refresh() async {
    if (_level == PriorityLevel.normal || !Platform.isLinux) return;
    try {
      await _linux(_level, onlyNew: true);
    } on Object {
      // best effort
    }
  }

  /// Current nice value of this process (main thread), or null when unknown.
  static int? currentNice() {
    try {
      if (!Platform.isLinux) return null;
      final s = File('/proc/self/stat').readAsStringSync();
      final f = s.substring(s.lastIndexOf(')') + 2).split(' ');
      // tryParse: malformed stat field -> null ("unknown"), per the doc above.
      return int.tryParse(f[16]); // field 19
    } on Object {
      return null;
    }
  }

  Future<PriorityResult> _linux(
    PriorityLevel level, {
    bool onlyNew = false,
  }) async {
    final tids = <int>[];
    try {
      for (final e in Directory('/proc/self/task').listSync()) {
        final t = int.tryParse(
          e.uri.pathSegments.where((s) => s.isNotEmpty).last,
        );
        if (t != null && !_done.contains(t)) tids.add(t);
      }
    } on Object {
      tids.add(pid);
    }
    if (tids.isEmpty) return PriorityResult(level, true, 'no new threads');
    final cur = currentNice();
    if (cur != null && cur >= level.nice && !onlyNew) {
      _done.addAll(tids);
      return PriorityResult(
        level,
        true,
        'already at nice $cur (>= ${level.nice}); unchanged',
      );
    }
    final r = await _run('renice', <String>[
      '-n',
      '${level.nice}',
      '-p',
      ...tids.map((t) => '$t'),
    ]);
    final ok = r != null && r.exitCode == 0;
    if (ok) _done.addAll(tids);
    var detail = ok
        ? 'renice -n ${level.nice} on ${tids.length} thread(s)'
        : 'renice unavailable or refused';
    // IO class: idle for `idle`, best-effort lowest for `low`. One shell loop = one process.
    final cls = level == PriorityLevel.idle ? '-c3' : '-c2 -n7';
    final io = await _run('sh', <String>[
      '-c',
      'for t in "\$@"; do ionice $cls -p "\$t" || exit 1; done',
      'sh',
      ...tids.map((t) => '$t'),
    ]);
    detail += (io != null && io.exitCode == 0)
        ? '; ionice ${level == PriorityLevel.idle ? 'idle' : 'best-effort 7'}'
        : '; ionice unavailable';
    return PriorityResult(level, ok, detail);
  }

  Future<PriorityResult> _mac(PriorityLevel level) async {
    final r = await _run('renice', <String>[
      '-n',
      '${level.nice}',
      '-p',
      '$pid',
    ]);
    final ok = r != null && r.exitCode == 0;
    final tp = await _run('taskpolicy', <String>[
      '-b',
      '-p',
      '$pid',
    ]); // background QoS: lowers IO/CPU class
    return PriorityResult(
      level,
      ok,
      '${ok ? 'renice -n ${level.nice}' : 'renice failed'}; taskpolicy -b ${tp != null && tp.exitCode == 0 ? 'ok' : 'unavailable'}',
    );
  }

  Future<PriorityResult> _windows(PriorityLevel level) async {
    final cls = level == PriorityLevel.idle ? 'Idle' : 'BelowNormal';
    final r = await _run('powershell', <String>[
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      '(Get-Process -Id $pid).PriorityClass = "$cls"',
    ]);
    final ok = r != null && r.exitCode == 0;
    return PriorityResult(
      level,
      ok,
      ok ? 'PriorityClass = $cls' : 'powershell PriorityClass change failed',
    );
  }
}
