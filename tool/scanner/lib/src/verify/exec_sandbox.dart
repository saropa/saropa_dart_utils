/// Hardened child-process runner for generated harnesses (F1/F3/F9).
///
/// Everything that executes generated or repo-influenced code goes through
/// [runSandboxed]: scrubbed environment, hard SIGKILL on timeout, output size
/// caps, fresh working directory. This is NOT an OS sandbox (no network or
/// filesystem isolation); it removes env-secret leakage, runaway processes and
/// unbounded output. Callers must additionally gate on an explicit opt-in.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

/// Thrown when execution is requested without the explicit opt-in.
class ExecNotAllowed implements Exception {
  ExecNotAllowed(this.what);
  final String what;
  @override
  String toString() => 'Execution of $what is disabled; pass allowExec: true (CLI: --allow-exec)';
}

/// Outcome of [runSandboxed].
class SandboxResult {
  SandboxResult(this.exitCode, this.stdout, this.stderr, {this.timedOut = false, this.outputExceeded = false, this.pid = 0});
  final int pid;
  final int exitCode;
  final String stdout;
  final String stderr;
  final bool timedOut;
  final bool outputExceeded;
  bool memoryExceeded = false;
  bool get killed => timedOut || outputExceeded || memoryExceeded;
}

/// Minimal environment for a child: no inherited secrets, HOME inside [work].
Map<String, String> scrubbedEnvironment(String work, {String? exe, Map<String, String> extra = const <String, String>{}}) {
  final String exeDir = exe != null && p.isAbsolute(exe) ? p.dirname(exe) : '';
  return <String, String>{
    'PATH': <String>[if (exeDir.isNotEmpty) exeDir, if (Platform.isWindows) r'C:\Windows\System32' else '/usr/bin:/bin'].join(Platform.isWindows ? ';' : ':'),
    'HOME': work,
    'USERPROFILE': work,
    'TMPDIR': work,
    'TEMP': work,
    'TMP': work,
    'DART_DISABLE_TELEMETRY': 'true',
    'DART_SUPPRESS_ANALYTICS': 'true',
    if (Platform.isWindows && Platform.environment['SYSTEMROOT'] != null) 'SYSTEMROOT': Platform.environment['SYSTEMROOT']!,
    ...extra,
  };
}

/// Creates a fresh private temp directory.
Directory freshTempDir(String prefix) => Directory.systemTemp.createTempSync(prefix);

/// Runs [exe] with [args] in [workingDirectory] with a scrubbed environment.
/// Kills the process (SIGKILL) on [timeout] or when combined output exceeds
/// [maxOutputBytes]. Never inherits the parent environment.
Future<SandboxResult> runSandboxed(
  String exe,
  List<String> args, {
  required String workingDirectory,
  Map<String, String> extraEnv = const <String, String>{},
  Duration timeout = const Duration(seconds: 60),
  int maxOutputBytes = 1 << 20,
  int maxRssBytes = 6 << 30,
}) async {
  final Process proc = await Process.start(
    exe,
    args,
    workingDirectory: workingDirectory,
    environment: scrubbedEnvironment(workingDirectory, exe: exe, extra: extraEnv),
    includeParentEnvironment: false,
    runInShell: false,
  );
  int total = 0;
  bool exceeded = false;
  bool timedOut = false;
  final BytesBuilder out = BytesBuilder(copy: false);
  final BytesBuilder err = BytesBuilder(copy: false);
  void kill() => proc.kill(ProcessSignal.sigkill);
  StreamSubscription<List<int>> sub(Stream<List<int>> s, BytesBuilder into) => s.listen((List<int> chunk) {
        if (exceeded) return;
        if (total + chunk.length > maxOutputBytes) {
          exceeded = true;
          kill();
          return;
        }
        total += chunk.length;
        into.add(chunk);
      }, onError: (Object _) {});
  final StreamSubscription<List<int>> so = sub(proc.stdout, out);
  final StreamSubscription<List<int>> se = sub(proc.stderr, err);
  final Timer timer = Timer(timeout, () {
    timedOut = true;
    kill();
  });
  // Resident-memory watchdog (Linux): a runaway sample must not take the host down.
  bool memExceeded = false;
  Timer? mem;
  if (Platform.isLinux) {
    mem = Timer.periodic(const Duration(milliseconds: 200), (Timer _) {
      try {
        final String st = File('/proc/${proc.pid}/status').readAsStringSync();
        final RegExpMatch? m = RegExp(r'VmRSS:\s+(\d+) kB').firstMatch(st);
        if (m != null && int.parse(m.group(1)!) * 1024 > maxRssBytes) {
          memExceeded = true;
          kill();
        }
      } on Object {
        // process already gone
      }
    });
  }
  int code;
  try {
    code = await proc.exitCode;
  } finally {
    timer.cancel();
    mem?.cancel();
  }
  // Grandchildren may keep the pipes open; do not wait for them forever.
  await Future.wait(<Future<void>>[so.asFuture<void>().timeout(const Duration(seconds: 2), onTimeout: () {}), se.asFuture<void>().timeout(const Duration(seconds: 2), onTimeout: () {})]).catchError((Object _) => <void>[]);
  await so.cancel();
  await se.cancel();
  return SandboxResult(code, utf8.decode(out.takeBytes(), allowMalformed: true), utf8.decode(err.takeBytes(), allowMalformed: true), timedOut: timedOut, outputExceeded: exceeded, pid: proc.pid)..memoryExceeded = memExceeded;
}

/// Unguessable per-run token embedded in harness result lines.
String newNonce() {
  final Random r = Random.secure();
  return List<String>.generate(16, (int _) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

// ---- import URI allow-list (F7) ------------------------------------------

const Set<String> _allowedCoreLibs = <String>{'core', 'async', 'convert', 'math', 'collection', 'typed_data'};
final RegExp _pkgImport = RegExp(r'^package:saropa_dart_utils/[A-Za-z0-9_]+(?:/[A-Za-z0-9_]+)*\.dart$');

/// True when [uri] may be interpolated into harness source.
///
/// [packages] names additional third-party packages (resolved by pub for this
/// run) whose plain `package:<name>/<path>.dart` URIs are also allowed.
bool isAllowedImportUri(String uri, {Set<String> packages = const <String>{}}) {
  if (uri.length > 200) return false;
  if (uri.startsWith('dart:')) return _allowedCoreLibs.contains(uri.substring(5));
  if (_pkgImport.hasMatch(uri)) return true;
  final RegExpMatch? m = _anyPkgImport.firstMatch(uri);
  return m != null && packages.contains(m.group(1));
}

final RegExp _anyPkgImport = RegExp(r'^package:([a-z_][a-z0-9_]{0,63})/[A-Za-z0-9_]+(?:/[A-Za-z0-9_]+)*\.dart$');

/// Generated sibling library written by the verifier (`x<N>.dart`).
bool isLocalHarnessLib(String name) => RegExp(r'^x\d{1,6}\.dart$').hasMatch(name);

/// Returns [uri] unchanged or throws [ArgumentError].
String requireAllowedImport(String uri, {Set<String> packages = const <String>{}}) {
  if (!isAllowedImportUri(uri, packages: packages)) throw ArgumentError.value(uri, 'import', 'import URI not on the allow-list');
  return uri;
}

/// Makes [s] safe inside a `//` comment (no line breaks of any kind).
String commentSafe(String s) => s.replaceAll(RegExp(r'[\u0000-\u001f\u007f\u0085\u2028\u2029]'), ' ');

/// True when [expr] is a plausible single expression (no statement breaks).
bool isPlainExpression(String expr) =>
    expr.length <= 2000 && !RegExp(r'[\u0000-\u001f\u007f\u0085\u2028\u2029;]').hasMatch(expr);
