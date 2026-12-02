/// Small OS helpers shared by the governor. Everything here is best effort and
/// must never throw to the caller.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Result of [runQuiet].
class QuietResult {
  QuietResult(this.exitCode, this.stdout, this.stderr);
  final int exitCode;
  final String stdout;
  final String stderr;
}

/// Runs [exe] with a hard [timeout]; returns null when it cannot be started or times out.
/// The child is killed on timeout (it is our own helper process, never a foreign one).
Future<QuietResult?> runQuiet(
  String exe,
  List<String> args, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  Process p;
  try {
    p = await Process.start(exe, args, runInShell: false);
  } on Object {
    return null;
  }
  final out = StringBuffer();
  final err = StringBuffer();
  final so = p.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .forEach(out.write);
  final se = p.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .forEach(err.write);
  try {
    final code = await p.exitCode.timeout(timeout);
    await so;
    await se;
    return QuietResult(code, out.toString(), err.toString());
  } on Object {
    p.kill();
    return null;
  }
}

/// True when [pid] is a live process (best effort; unknown counts as alive only
/// when the check itself is inconclusive).
bool pidAlive(int pid) {
  try {
    if (Platform.isLinux) {
      if (Directory('/proc/self').existsSync())
        return Directory('/proc/$pid').existsSync();
    }
    if (Platform.isWindows) {
      final r = Process.runSync('tasklist', <String>[
        '/FI',
        'PID eq $pid',
        '/NH',
        '/FO',
        'CSV',
      ]);
      return r.exitCode == 0 && RegExp('"$pid"').hasMatch(r.stdout.toString());
    }
    final r = Process.runSync('kill', <String>['-0', '$pid']);
    if (r.exitCode == 0) return true;
    return r.stderr.toString().toLowerCase().contains(
          'not permitted',
        ); // EPERM: exists, other user
  } on Object {
    return true; // inconclusive: prefer "alive"; the heartbeat age still catches dead holders
  }
}

/// Kernel start time of [pid] (Linux only; field 22 of /proc/PID/stat), used to
/// detect pid reuse. Null elsewhere.
String? procStartToken(int pid) {
  try {
    if (!Platform.isLinux) return null;
    final s = File('/proc/$pid/stat').readAsStringSync();
    return _statFields(s)?[19]; // index after the comm field: see _statFields
  } on Object {
    return null;
  }
}

/// Fields of /proc/PID/stat after the `(comm)` entry; index 0 is the state (field 3).
List<String>? _statFields(String s) {
  final close = s.lastIndexOf(')');
  if (close < 0) return null;
  final rest = s.substring(close + 2).split(' ');
  return rest.length > 20 ? rest : null;
}

/// utime+stime in clock ticks for [pid] (Linux), or null.
int? cpuTicks(int pid) {
  try {
    final f = _statFields(File('/proc/$pid/stat').readAsStringSync());
    if (f == null) return null;
    // tryParse: malformed /proc fields yield null ("unknown") not a throw.
    final utime = int.tryParse(f[11]); // utime (14) minus 3
    final stime = int.tryParse(f[12]); // stime (15) minus 3
    if (utime == null || stime == null) return null;
    return utime + stime;
  } on Object {
    return null;
  }
}

/// Per-user cache directory for machine-wide governor state.
String machineCacheDir({Map<String, String>? env}) {
  final e = env ?? Platform.environment;
  final override = e['SAROPA_SCAN_CACHE_DIR'];
  if (override != null && override.isNotEmpty) return override;
  final sep = Platform.pathSeparator;
  try {
    if (Platform.isWindows) {
      final base = e['LOCALAPPDATA'] ?? e['TEMP'] ?? Directory.systemTemp.path;
      return '$base${sep}saropa_scan';
    }
    final home = e['HOME'];
    if (Platform.isMacOS && home != null)
      return '$home/Library/Caches/saropa_scan';
    final xdg = e['XDG_CACHE_HOME'];
    if (xdg != null && xdg.isNotEmpty) return '$xdg/saropa_scan';
    if (home != null && home.isNotEmpty) return '$home/.cache/saropa_scan';
  } on Object {
    // fall through
  }
  return '${Directory.systemTemp.path}${sep}saropa_scan';
}

/// This process's pid (avoids shadowing by parameters named `pid`).
int get selfPid => pid;
