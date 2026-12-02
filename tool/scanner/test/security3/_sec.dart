/// Shared harness for the security3 attack tests: runs the REAL executable
/// (compiled once, or `SEC3_EXE=/path/to/saropa_scan`) in an isolated HOME with a
/// scrubbed environment and a hard time-box, inside temp dirs only.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Real SDK `dart` (used to compile / as JIT fallback).
final String dartBin = Platform.resolvedExecutable;

List<String>? _base;

/// argv prefix that starts the scanner: compiled exe (preferred) or JIT fallback.
Future<List<String>> scannerBase() async {
  if (_base != null) return _base!;
  final String? env = Platform.environment['SEC3_EXE'];
  if (env != null && env.isNotEmpty && File(env).existsSync())
    return _base = <String>[env];
  // One shared build per source state (the four test files run in separate isolates): reuse it while it is newer than lib/ and bin/.
  final Directory shared = Directory(
    p.join(Directory.systemTemp.path, 'sec3_exe_shared'),
  )..createSync(recursive: true);
  final File exe = File(p.join(shared.path, 'saropa_scan'));
  DateTime newest = DateTime.fromMillisecondsSinceEpoch(0);
  for (final String d in <String>['lib', 'bin']) {
    for (final FileSystemEntity e in Directory(
      p.join(Directory.current.path, d),
    ).listSync(recursive: true, followLinks: false)) {
      if (e is File && e.path.endsWith('.dart')) {
        final DateTime m = e.lastModifiedSync();
        if (m.isAfter(newest)) newest = m;
      }
    }
  }
  if (exe.existsSync() && exe.lastModifiedSync().isAfter(newest))
    return _base = <String>[exe.path];
  final String tmpExe = p.join(
    shared.path,
    'build_${pid}_${DateTime.now().microsecondsSinceEpoch}',
  );
  final ProcessResult r = await Process.run(
      dartBin,
      <String>[
        'compile',
        'exe',
        p.join(Directory.current.path, 'bin', 'saropa_scan.dart'),
        '-o',
        tmpExe,
      ],
      workingDirectory: Directory.current.path);
  if (r.exitCode == 0 && File(tmpExe).existsSync()) {
    File(tmpExe).renameSync(exe.path);
    return _base = <String>[exe.path];
  }
  return _base = <String>[
    dartBin,
    p.join(Directory.current.path, 'bin', 'saropa_scan.dart'),
  ];
}

class Res {
  Res(this.code, this.out, this.err, this.timedOut, this.elapsed);
  final int code;
  final String out;
  final String err;
  final bool timedOut;
  final Duration elapsed;
  String get all => '$out\n$err';
}

/// One isolated world: a temp dir with `home/` (HOME, XDG_*), a repo helper and outside "victim" space.
class World {
  World() : dir = Directory.systemTemp.createTempSync('sec3_') {
    Directory(home).createSync(recursive: true);
    Directory(tmp).createSync(recursive: true);
    Directory(outside).createSync(recursive: true);
  }
  final Directory dir;
  String get home => p.join(dir.path, 'home');

  /// TMPDIR of every child process: lets a test see whether a harness / temp copy was created.
  String get tmp => p.join(dir.path, 'tmp');

  /// Directory the attacks try to write into; every test asserts it stays empty / unchanged.
  String get outside => p.join(dir.path, 'outside');
  void dispose() {
    try {
      dir.deleteSync(recursive: true);
    } on Object {
      // best effort
    }
  }

  Map<String, String> env({
    String? path,
    Map<String, String> extra = const <String, String>{},
  }) =>
      <String, String>{
        'PATH': path ?? '/usr/bin:/bin:${File(dartBin).parent.path}',
        'HOME': home,
        'TMPDIR': tmp,
        'XDG_CACHE_HOME': p.join(home, 'cache'),
        'XDG_CONFIG_HOME': p.join(home, 'config'),
        'GIT_AUTHOR_NAME': 'a',
        'GIT_AUTHOR_EMAIL': 'a@b.c',
        'GIT_COMMITTER_NAME': 'a',
        'GIT_COMMITTER_EMAIL': 'a@b.c',
        'GIT_CONFIG_NOSYSTEM': '1',
        'GIT_TERMINAL_PROMPT': '0',
        ...extra,
      };

  /// Runs the scanner with [args] (time-boxed, killed on timeout).
  Future<Res> run(
    List<String> args, {
    required String cwd,
    String? path,
    Map<String, String> extra = const <String, String>{},
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final List<String> base = await scannerBase();
    final Stopwatch sw = Stopwatch()..start();
    final Process proc = await Process.start(
      base.first,
      <String>[...base.skip(1), ...args],
      workingDirectory: cwd,
      environment: env(path: path, extra: extra),
      includeParentEnvironment: false,
    );
    final StringBuffer o = StringBuffer(), e = StringBuffer();
    final Future<void> fo = proc.stdout
        .transform(utf8.decoder)
        .forEach((s) => o.length < 4000000 ? o.write(s) : null);
    final Future<void> fe = proc.stderr
        .transform(utf8.decoder)
        .forEach((s) => e.length < 4000000 ? e.write(s) : null);
    unawaited(proc.stdin.close().catchError((Object _) {}));
    bool timedOut = false;
    final Timer t = Timer(timeout, () {
      timedOut = true;
      proc.kill(ProcessSignal.sigkill);
    });
    final int code = await proc.exitCode;
    t.cancel();
    await Future.wait(<Future<void>>[fo, fe])
        .timeout(const Duration(seconds: 5), onTimeout: () => <void>[]);
    return Res(code, '$o', '$e', timedOut, sw.elapsed);
  }

  /// Plain command (git etc.) in [cwd] with the isolated env.
  ProcessResult sh(String exe, List<String> args, String cwd) =>
      Process.runSync(
        exe,
        args,
        workingDirectory: cwd,
        environment: env(),
        includeParentEnvironment: false,
      );

  /// A git repo with pubspec + `lib/a.dart` that triggers `string.ensurePrefix` (safe fix).
  Directory repo({String name = 'proj', bool git = true, bool commit = true}) {
    final Directory r = Directory(p.join(dir.path, name))
      ..createSync(recursive: true);
    File(p.join(r.path, 'pubspec.yaml'))
        .writeAsStringSync('name: demo\nenvironment: {sdk: ^3.0.0}\n');
    Directory(p.join(r.path, 'lib')).createSync();
    File(p.join(r.path, 'lib', 'a.dart')).writeAsStringSync(ensurePrefixSrc);
    if (git) {
      sh('git', <String>['init', '-q'], r.path);
      if (commit) {
        sh('git', <String>['add', '-A'], r.path);
        sh('git', <String>['commit', '-qm', 'i'], r.path);
      }
    }
    return r;
  }
}

const String ensurePrefixSrc =
    'String f(String a, String b) {\n  return !a.startsWith(b) ? b + a : a;\n}\n';

/// Flags that make scan/fix deterministic and fast.
const List<String> fast = <String>['--lenient-verification'];

/// Sorted `relpath:size` listing of every entry below [d] (links shown as `->target`), for "nothing changed" checks.
List<String> listing(String d) {
  final Directory dd = Directory(d);
  if (!dd.existsSync()) return <String>[];
  final List<String> out = <String>[];
  for (final FileSystemEntity e in dd.listSync(
    recursive: true,
    followLinks: false,
  )) {
    final String rel = p.relative(e.path, from: d);
    if (e is Link) {
      out.add('$rel->${e.targetSync()}');
    } else if (e is File) {
      out.add('$rel:${e.lengthSync()}');
    } else {
      out.add('$rel/');
    }
  }
  return out..sort();
}
