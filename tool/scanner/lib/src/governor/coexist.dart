/// Best-effort detection of a busy Dart analysis server / saropa_lints plugin.
/// Read-only: never signals or kills any process.
library;

import 'dart:async';
import 'dart:io';

// Sorted: parent-relative imports precede sibling imports.
import '../round_to.dart'; // roundTo: tryParse-based rounding (replaces double.parse)
import 'platform.dart';

/// A process with its recent CPU use (percent of ONE core).
class ProcSample {
  const ProcSample(this.pid, this.cmd, this.cpuPercent);
  final int pid;
  final String cmd;
  final double cpuPercent;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'pid': pid,
        'cmd': cmd.length > 160 ? cmd.substring(0, 160) : cmd,
        'cpu': cpuPercent,
      };
}

/// Lists candidate processes (already filtered or not; the detector filters again).
abstract class ProcessLister {
  Future<List<ProcSample>> list();
}

class FakeLister implements ProcessLister {
  FakeLister(this.procs);
  List<ProcSample> procs;
  int calls = 0;
  @override
  Future<List<ProcSample>> list() async {
    calls++;
    return procs;
  }
}

/// Picks the platform lister.
ProcessLister platformLister() {
  if (Platform.isLinux) return LinuxProcLister();
  if (Platform.isMacOS) return PsLister();
  if (Platform.isWindows) return WindowsLister();
  return FakeLister(const <ProcSample>[]);
}

final RegExp _candidate = RegExp(
  r'analysis_server|saropa_lints|lsp_server|language-server|analyzer_plugin',
);

/// True when [cmd] looks like the analysis server or a saropa_lints plugin/LSP process.
bool isAnalyzerCommand(String cmd) {
  if (cmd.contains('saropa_scan'))
    return false; // a scanner, handled by locks/slots
  return _candidate.hasMatch(cmd);
}

/// Linux: scan /proc/PID/cmdline (cheap), then two-point CPU sampling for matches only.
class LinuxProcLister implements ProcessLister {
  LinuxProcLister({this.window = const Duration(milliseconds: 150)});
  final Duration window;

  @override
  Future<List<ProcSample>> list() async {
    final found = <int, String>{};
    try {
      for (final e in Directory('/proc').listSync(followLinks: false)) {
        final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
        final id = int.tryParse(name);
        if (id == null || id == pid) continue;
        try {
          final raw = File('/proc/$id/cmdline').readAsBytesSync();
          if (raw.isEmpty) continue;
          final cmd =
              String.fromCharCodes(raw.map((b) => b == 0 ? 32 : b)).trim();
          if (isAnalyzerCommand(cmd)) found[id] = cmd;
        } on Object {
          // process vanished or unreadable
        }
      }
    } on Object {
      return const <ProcSample>[];
    }
    if (found.isEmpty) return const <ProcSample>[];
    final t0 = <int, int>{for (final p in found.keys) p: cpuTicks(p) ?? -1};
    final sw = Stopwatch()..start();
    await Future<void>.delayed(window);
    final secs = sw.elapsedMicroseconds / 1e6;
    final out = <ProcSample>[];
    for (final p in found.keys) {
      final a = t0[p]!;
      final b = cpuTicks(p);
      if (a < 0 || b == null) continue;
      out.add(
        ProcSample(p, found[p]!, (b - a) / 100.0 / secs * 100),
      ); // CLK_TCK assumed 100
    }
    return out;
  }
}

/// macOS (and generic POSIX): `ps` with recent-CPU column.
class PsLister implements ProcessLister {
  @override
  Future<List<ProcSample>> list() async {
    final r = await runQuiet('ps', <String>['-axo', 'pid=,pcpu=,args=']);
    if (r == null || r.exitCode != 0) return const <ProcSample>[];
    return parsePs(r.stdout);
  }

  static List<ProcSample> parsePs(String s) {
    final out = <ProcSample>[];
    for (final line in s.split('\n')) {
      final m = RegExp(r'^\s*(\d+)\s+([\d.]+)\s+(.*)$').firstMatch(line);
      if (m == null) continue;
      final cmd = m.group(3)!;
      // tryParse: skip the line when the pid digits overflow instead of
      // throwing out of the whole ps parse.
      final procPid = int.tryParse(m.group(1) ?? '');
      if (procPid == null) continue;
      if (procPid == pid || !isAnalyzerCommand(cmd)) continue;
      out.add(
        ProcSample(
          procPid,
          cmd,
          double.tryParse(m.group(2)!) ?? 0,
        ),
      );
    }
    return out;
  }
}

/// Windows: PowerShell CIM (slow start; used once per TTL). Untested on a real Windows host.
class WindowsLister implements ProcessLister {
  @override
  Future<List<ProcSample>> list() async {
    final r = await runQuiet(
        'powershell',
        <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r'''Get-CimInstance Win32_PerfFormattedData_PerfProc_Process | Where-Object { $_.Name -like 'dart*' } | ForEach-Object { $p=Get-CimInstance Win32_Process -Filter ('ProcessId='+$_.IDProcess); "$($_.IDProcess)`t$($_.PercentProcessorTime)`t$($p.CommandLine)" }''',
        ],
        timeout: const Duration(seconds: 10));
    if (r == null || r.exitCode != 0) return const <ProcSample>[];
    return parseWindows(r.stdout);
  }

  static List<ProcSample> parseWindows(String s) {
    final out = <ProcSample>[];
    for (final line in s.split('\n')) {
      final parts = line.trim().split('\t');
      if (parts.length < 3) continue;
      final pidV = int.tryParse(parts[0]);
      if (pidV == null || pidV == pid || !isAnalyzerCommand(parts[2])) continue;
      out.add(ProcSample(pidV, parts[2], double.tryParse(parts[1]) ?? 0));
    }
    return out;
  }
}

/// Result of a detection pass.
class Coexistence {
  const Coexistence(this.procs, this.cpuPercent, this.busy, this.threshold);
  final List<ProcSample> procs;

  /// Combined CPU of the detected analyzer processes, percent of one core.
  final double cpuPercent;
  final bool busy;
  final double threshold;

  bool get detected => procs.isNotEmpty;

  String? get reason => busy
      ? 'saropa_lints / Dart analysis is running (${cpuPercent.toStringAsFixed(0)}% of a core across ${procs.length} process${procs.length == 1 ? '' : 'es'})'
      : null;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'detected': detected,
        'busy': busy,
        'cpuPercent': roundTo(cpuPercent, 1),
        'thresholdPercent': threshold,
        'processes': <Map<String, dynamic>>[for (final p in procs) p.toJson()],
      };
}

/// Detects a busy analyzer; results are cached for [ttl] (cheap per-batch calls).
class CoexistenceDetector {
  CoexistenceDetector(
    this.lister, {
    this.busyPercent = 50,
    this.ttl = const Duration(seconds: 15),
  });

  final ProcessLister lister;

  /// Combined CPU (percent of one core) above which analysis counts as busy.
  final double busyPercent;
  final Duration ttl;
  Coexistence? _last;
  final Stopwatch _age = Stopwatch();

  Future<Coexistence> detect({bool force = false}) async {
    final l = _last;
    if (!force && l != null && _age.elapsed < ttl) return l;
    List<ProcSample> procs;
    try {
      procs =
          (await lister.list()).where((p) => isAnalyzerCommand(p.cmd)).toList();
    } on Object {
      procs = const <ProcSample>[];
    }
    final cpu = procs.fold<double>(0, (a, p) => a + p.cpuPercent);
    final c = Coexistence(procs, cpu, cpu > busyPercent, busyPercent);
    _last = c;
    _age
      ..reset()
      ..start();
    return c;
  }
}
