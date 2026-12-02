/// System load / memory sampling behind an interface (injectable in tests).
library;

import 'dart:async';
import 'dart:io';

import 'platform.dart';

/// One reading of machine state. Null fields mean "unknown on this platform".
class SystemSample {
  const SystemSample({
    required this.cores,
    this.load1,
    this.psiCpu10,
    this.freeMemMb,
    this.totalMemMb,
    this.source = 'fixed',
  });

  final int cores;

  /// 1-minute load average (Windows: CPU utilisation scaled to cores).
  final double? load1;

  /// Linux PSI `some avg10` for CPU, percent (0..100).
  final double? psiCpu10;

  /// Memory available to start new work without swapping, MB.
  final int? freeMemMb;
  final int? totalMemMb;

  /// Which implementation produced this (`linux`, `macos`, `windows`, `fixed`, `fake`).
  final String source;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'cores': cores,
        'load1': load1,
        'psiCpu10': psiCpu10,
        'freeMemMb': freeMemMb,
        'totalMemMb': totalMemMb,
        'source': source,
      };
}

abstract class SystemSampler {
  Future<SystemSample> sample();
}

/// Safe fallback: knows only the core count.
class FixedSampler implements SystemSampler {
  FixedSampler({int? cores}) : _cores = cores ?? Platform.numberOfProcessors;
  final int _cores;
  @override
  Future<SystemSample> sample() async => SystemSample(cores: _cores);
}

/// Deterministic sampler for tests: returns the queued samples in order, then repeats the last.
class FakeSampler implements SystemSampler {
  FakeSampler(List<SystemSample> samples) : _q = List<SystemSample>.of(samples);
  final List<SystemSample> _q;
  int calls = 0;
  @override
  Future<SystemSample> sample() async {
    calls++;
    return _q.length > 1 ? _q.removeAt(0) : _q.first;
  }
}

/// Picks the platform implementation; any failure degrades to [FixedSampler] values.
SystemSampler platformSampler() {
  if (Platform.isLinux) return LinuxSampler();
  if (Platform.isMacOS) return MacSampler();
  if (Platform.isWindows) return WindowsSampler();
  return FixedSampler();
}

/// Wraps a sampler with a time-to-live cache so per-batch calls stay cheap.
class CachedSampler implements SystemSampler {
  CachedSampler(this.inner, {this.ttl = const Duration(seconds: 1)});
  final SystemSampler inner;
  final Duration ttl;
  SystemSample? _last;
  final Stopwatch _age = Stopwatch();

  @override
  Future<SystemSample> sample() async {
    final l = _last;
    if (l != null && _age.elapsed < ttl) return l;
    SystemSample s;
    try {
      s = await inner.sample();
    } on Object {
      s = SystemSample(cores: Platform.numberOfProcessors);
    }
    _last = s;
    _age
      ..reset()
      ..start();
    return s;
  }
}

class LinuxSampler implements SystemSampler {
  @override
  Future<SystemSample> sample() async {
    final cores = Platform.numberOfProcessors;
    double? load;
    double? psi;
    int? free;
    int? total;
    try {
      load = double.tryParse(
        File('/proc/loadavg').readAsStringSync().split(' ').first,
      );
    } on Object {
      // unknown
    }
    try {
      for (final l in File('/proc/pressure/cpu').readAsLinesSync()) {
        if (l.startsWith('some')) {
          final m = RegExp(r'avg10=([\d.]+)').firstMatch(l);
          psi = m == null ? null : double.tryParse(m.group(1)!);
        }
      }
    } on Object {
      // PSI not available
    }
    try {
      for (final l in File('/proc/meminfo').readAsLinesSync()) {
        if (l.startsWith('MemAvailable:')) free = parseKb(l);
        if (l.startsWith('MemTotal:')) total = parseKb(l);
      }
    } on Object {
      // unknown
    }
    return SystemSample(
      cores: cores,
      load1: load,
      psiCpu10: psi,
      freeMemMb: free,
      totalMemMb: total,
      source: 'linux',
    );
  }

  static int? parseKb(String line) {
    final m = RegExp(r'(\d+)\s*kB').firstMatch(line);
    // tryParse: overflowing digits -> null (unknown) instead of throwing.
    final kb = m == null ? null : int.tryParse(m.group(1) ?? '');
    return kb == null ? null : kb ~/ 1024;
  }
}

class MacSampler implements SystemSampler {
  @override
  Future<SystemSample> sample() async {
    final cores = Platform.numberOfProcessors;
    double? load;
    int? free;
    final la = await runQuiet('sysctl', <String>['-n', 'vm.loadavg']);
    if (la != null && la.exitCode == 0) load = parseMacLoad(la.stdout);
    final vm = await runQuiet('vm_stat', <String>[]);
    if (vm != null && vm.exitCode == 0) free = parseVmStat(vm.stdout);
    return SystemSample(
      cores: cores,
      load1: load,
      freeMemMb: free,
      source: 'macos',
    );
  }

  /// `{ 1.52 1.40 1.35 }` -> 1.52
  static double? parseMacLoad(String s) {
    final m = RegExp(r'([\d.]+)').firstMatch(s);
    return m == null ? null : double.tryParse(m.group(1)!);
  }

  /// free + inactive + speculative pages, in MB.
  static int? parseVmStat(String s) {
    final ps = RegExp(r'page size of (\d+) bytes').firstMatch(s);
    // WHY: 4096 is only a safe default when the header is absent. If the header
    // matched but its number is unparseable (e.g. overflow), the output is
    // corrupt, so report unknown (null) rather than guess a page size.
    final int size;
    if (ps == null) {
      size = 4096;
    } else {
      final parsed = int.tryParse(ps.group(1) ?? '');
      if (parsed == null) return null;
      size = parsed;
    }
    var pages = 0;
    var any = false;
    for (final key in <String>[
      'Pages free',
      'Pages inactive',
      'Pages speculative',
    ]) {
      final m = RegExp('$key:\\s+(\\d+)').firstMatch(s);
      if (m != null) {
        // tryParse: only count a page figure that parses, so garbage yields
        // null (unknown) rather than a throw or a misleading zero.
        final n = int.tryParse(m.group(1) ?? '');
        if (n != null) {
          pages += n;
          any = true;
        }
      }
    }
    return any ? pages * size ~/ (1024 * 1024) : null;
  }
}

/// Windows: PowerShell CIM. Slow to start (hundreds of ms), so wrap in [CachedSampler] with a long ttl.
class WindowsSampler implements SystemSampler {
  @override
  Future<SystemSample> sample() async {
    final cores = Platform.numberOfProcessors;
    final r = await runQuiet(
        'powershell',
        <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r'$o=Get-CimInstance Win32_OperatingSystem; $c=(Get-CimInstance Win32_Processor | Measure-Object -Property LoadPercentage -Average).Average; "$($o.FreePhysicalMemory) $($o.TotalVisibleMemorySize) $c"',
        ],
        timeout: const Duration(seconds: 8));
    if (r == null || r.exitCode != 0)
      return SystemSample(cores: cores, source: 'windows');
    return parseWindows(r.stdout, cores);
  }

  static SystemSample parseWindows(String s, int cores) {
    final parts = s.trim().split(RegExp(r'\s+'));
    int? freeKb;
    int? totalKb;
    double? cpu;
    if (parts.isNotEmpty) freeKb = int.tryParse(parts[0]);
    if (parts.length > 1) totalKb = int.tryParse(parts[1]);
    if (parts.length > 2) cpu = double.tryParse(parts[2]);
    return SystemSample(
      cores: cores,
      load1: cpu == null ? null : cpu / 100 * cores,
      freeMemMb: freeKb == null ? null : freeKb ~/ 1024,
      totalMemMb: totalKb == null ? null : totalKb ~/ 1024,
      source: 'windows',
    );
  }
}
