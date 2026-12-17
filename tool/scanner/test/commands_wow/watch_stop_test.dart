/// `watch` stop handling: a stop signal interrupts the rescan in flight and
/// decides the exit code.
library;

import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/commands/wow_watch.dart';
import 'package:test/test.dart';

/// Enough files to pass the engine's parallel threshold and fill many batches,
/// so a pooled scan with several workers still has work left when stopped.
const int _poolFiles = 200;

/// A throwaway project with [files] Dart files. Up to three changed files are
/// rescanned one by one, more go through one whole-project scan.
Directory _project(int files) {
  final Directory d = Directory.systemTemp.createTempSync('saropa_stop_');
  addTearDown(() => d.deleteSync(recursive: true));
  File(p.join(d.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
  Directory(p.join(d.path, 'lib')).createSync();
  for (int i = 0; i < files; i++) {
    File(p.join(d.path, 'lib', 'f$i.dart'))
        .writeAsStringSync('void f$i() {}\n');
  }
  return d;
}

/// Deterministic mid-scan hook: calls [onFirstBatch] from inside the engine as
/// soon as it has consumed its first batch, and records every count after that.
/// No timers, so the result does not depend on how the scan is scheduled.
class _ScanHook extends ProgressReporter {
  _ScanHook() : super(ProgressMode.none, StringBuffer());

  /// Set by the signal watcher once `watch` has registered for signals.
  void Function()? onFirstBatch;

  /// Files finished at each batch the engine consumed.
  final List<int> batches = <int>[];

  /// Files the interrupted scan set out to process.
  int total = 0;

  @override
  void advance(
    String phase,
    int done,
    int total, {
    String? file,
    int cached = 0,
    bool force = false,
  }) {
    // Discovery and the initial 0/total event happen before any scanning.
    if (phase != 'scan' || done == 0) return;
    batches.add(done);
    this.total = total;
    if (batches.length == 1) onFirstBatch?.call();
  }
}

/// Runs `watch` once over [root], raising [signal] from [hook]. [jobs] above 1
/// lets a large project take the worker-pool path.
Future<(int, String)> _watchAndSignal(
  Directory root,
  String signal,
  _ScanHook hook, {
  int jobs = 1,
}) async {
  final ArgParser parser = ArgParser();
  final WatchCommand cmd = WatchCommand(
    watchSignals: (void Function(String) onStop) {
      hook.onFirstBatch = () => onStop(signal);
      return <StreamSubscription<ProcessSignal>>[];
    },
    fileScanProgress: hook,
  )..configure(parser);
  final StringBuffer out = StringBuffer();
  final int code = await cmd.run(
    parser.parse(<String>['--max-cycles', '1', '--root', root.path]),
    RunContext(
      root: root.path,
      config: ScanConfig.load(root.path),
      catalog: loadBuiltinCatalog(),
      out: out,
      err: StringBuffer(),
      progress: hook,
      jobs: jobs,
      useCache: false,
    ),
  );
  return (code, out.toString());
}

/// The watch cache text, or empty when nothing was saved.
String _cache(Directory root) {
  final File f = File(p.join(root.path, '.saropa', 'scan', 'watch_cache.json'));
  return f.existsSync() ? f.readAsStringSync() : '';
}

/// An interrupted watch prints no summary line and caches no result.
void _expectNothingKept(Directory root, String out) {
  expect(out, isEmpty);
  expect(_cache(root), isNot(contains('lib/f')));
}

void main() {
  for (final (String signal, int exit) in <(String, int)>[
    ('SIGINT', 130),
    ('SIGTERM', 143),
  ]) {
    // 3 files take the per-file path, 5 files one in-process project scan.
    for (final int files in <int>[3, 5]) {
      test('$signal during a rescan of $files files exits $exit', () async {
        final Directory root = _project(files);
        final _ScanHook hook = _ScanHook();
        final (int code, String out) =
            await _watchAndSignal(root, signal, hook);
        expect(code, exit);
        // One batch only: no further file was scanned after the stop.
        expect(hook.batches, hasLength(1));
        _expectNothingKept(root, out);
      });
    }

    test('$signal during a pooled rescan with 4 workers exits $exit', () async {
      final Directory root = _project(_poolFiles);
      final _ScanHook hook = _ScanHook();
      final (int code, String out) =
          await _watchAndSignal(root, signal, hook, jobs: 4);
      expect(code, exit);
      // The pool stopped part-way: one batch consumed, most files untouched.
      expect(hook.batches, hasLength(1));
      expect(hook.total, _poolFiles);
      expect(hook.batches.single, lessThan(_poolFiles));
      _expectNothingKept(root, out);
    });
  }

  test('an embedder token cancelled with SIGTERM exits 143', () async {
    final Directory root = _project(1);
    final CancelToken token = CancelToken()..cancel('SIGTERM');
    final StringBuffer out = StringBuffer();
    final int code = await runCli(
      <String>['watch', root.path, '--max-cycles', '1'],
      out: out,
      err: StringBuffer(),
      cancel: token,
    );
    expect(code, 143);
    expect('$out', isEmpty);
  });
}
