/// `saropa_scan watch`: poll for changes, rescan only changed files.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../models.dart' as m;
import '../progress.dart' show CancelToken, ProgressReporter;
import '../report/report.dart' show toolVersion;
import '../runner_api.dart';
import '../scan.dart';
import '../wow/incremental_cache.dart';
import 'wow_support.dart';
import '../signals.dart';
import '../state_dir.dart';

String _clock(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}';

/// Registers [onStop] for the process stop signals; the shape of
/// [watchStopSignals].
typedef StopSignalWatcher = List<StreamSubscription<ProcessSignal>> Function(
  void Function(String reason) onStop,
);

/// Cancels [to] when [from] is cancelled, keeping the reason. An already
/// cancelled [from] is applied at once, so the first poll never starts.
void _forwardCancel(CancelToken? from, CancelToken to) {
  // No embedder token: only process signals can stop the watch.
  if (from == null) return;
  void apply() => to.cancel(from.reason ?? 'cancelled');
  if (from.isCancelled) {
    apply();
  } else {
    unawaited(from.whenCancelled.then((_) => apply()));
  }
}

/// Exit code of a finished watch: 0 when it ran out of cycles, 143 for SIGTERM,
/// 130 for SIGINT and for any other embedder cancellation.
int _exitCodeFor(CancelToken stop) {
  if (!stop.isCancelled) return 0;
  return stop.reason == 'SIGTERM' ? 143 : 130;
}

/// `saropa_scan watch [path] [--interval ms]`.
class WatchCommand implements SubcommandRunner {
  /// [watchSignals] exists so tests can raise a stop signal on any host;
  /// [fileScanProgress] so they can raise it from inside a per-file rescan.
  WatchCommand({this.watchSignals = watchStopSignals, this.fileScanProgress});

  /// Source of stop signals.
  final StopSignalWatcher watchSignals;

  /// Observes per-file rescans. Null in the CLI: those rescans print no
  /// progress, only the pooled scan reports through the command context.
  final ProgressReporter? fileScanProgress;

  @override
  String get name => 'watch';
  @override
  String get description =>
      'Rescan on file changes and print a one-line summary per change (Ctrl-C to stop)';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addFlag(
        'json',
        negatable: false,
        help: 'Print one JSON object per line instead of text',
      )
      ..addOption(
        'interval',
        defaultsTo: '1000',
        help: 'Polling interval in milliseconds (minimum 50)',
      )
      ..addOption(
        'max-cycles',
        help: 'Stop after this many polls (default: run until Ctrl-C)',
      );
    addRootOption(parser);
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final String root = rootOf(args, c);
    // WHY: ArgResults typed accessor instead of a raw `args['k'] as T` cast (require_null_safe_json_access).
    final int interval = int.tryParse(args.option('interval') ?? '') ?? -1;
    // A shorter poll would spend the machine on directory walks.
    if (interval < 50) {
      throw const FormatException(
        '--interval must be an integer >= 50 (milliseconds)',
      );
    }
    final String? maxStr = args['max-cycles'] as String?;
    final int? maxCycles = maxStr == null ? null : int.tryParse(maxStr);
    // A given but unparsable or zero cycle count is a usage error, not "forever".
    if (maxStr != null && (maxCycles == null || maxCycles < 1)) {
      throw const FormatException('--max-cycles must be a positive integer');
    }
    final String? target = targetPath(args);
    final String? sub = target != null && !p.equals(target, root)
        ? p.relative(target, from: root).replaceAll(r'\', '/')
        : null;
    final bool json = args['json'] == true;
    final cfg = configFor(root, c);

    // One token for both the poll loop and any rescan in flight, so a stop
    // request interrupts the scan instead of waiting for it to finish. It also
    // remembers which signal arrived, which decides the exit code.
    final CancelToken stop = CancelToken();
    // Shared helper: cancels on SIGINT (and SIGTERM where the host supports it),
    // and never fails the command if a signal is unwatchable.
    final List<StreamSubscription<ProcessSignal>> subs =
        watchSignals(stop.cancel);
    _forwardCancel(c.cancel, stop);

    final IncrementalCache cache = IncrementalCache(
      stateUsable(root, 'watch_cache.json')
          ? p.join(root, '.saropa_scan', 'watch_cache.json')
          : p.join(
              Directory.systemTemp.createTempSync('saropa_watch_').path,
              'watch_cache.json',
            ),
      fingerprint: 'v$toolVersion:${c.catalog.length}',
    )..load();

    // [cancel] interrupts the scan; the result is then partial and the caller
    // must not cache it.
    Future<List<Map<String, dynamic>>> scanOne(
      String rel,
      CancelToken cancel,
    ) async {
      final ScanResult r = await runScanAsync(
        ScanOptions(
          root: root,
          paths: <String>[p.join(root, rel)],
          config: cfg,
          jobs: 1,
          useCache: false,
          useGitignore: c.useGitignore,
          progress: fileScanProgress,
          cancel: cancel,
        ),
        c.catalog,
      );
      return <Map<String, dynamic>>[
        for (final m.Finding f in r.findings) f.toJson(),
      ];
    }

    Map<String, String> snapshot() => readSources(
          root,
          projectDartFiles(
            root,
            cfg,
            useGitignore: c.useGitignore,
          ).where(
              (String f) => sub == null || f == sub || f.startsWith('$sub/')),
        );

    int total() {
      int n = 0;
      for (final String f in snapshot().keys) {
        n += cache.findingsFor(f)?.length ?? 0;
      }
      return n;
    }

    void emit(String text, Map<String, dynamic> j) =>
        c.out.writeln(json ? jsonEncode(j) : text);

    int cycles = 0;
    int last = -1;
    try {
      while (!stop.isCancelled) {
        cycles++;
        final Map<String, String> now = snapshot();
        final List<String> changed = cache.changed(now);
        final List<String> removed = <String>[
          for (final String f in cache.knownFiles)
            if (!now.containsKey(f) &&
                (sub == null || f == sub || f.startsWith('$sub/')))
              f,
        ];
        if (changed.isNotEmpty || removed.isNotEmpty) {
          int before = 0;
          for (final String f in <String>[...changed, ...removed]) {
            before += cache.findingsFor(f)?.length ?? 0;
          }
          int after = 0;
          if (changed.length > 3) {
            // Many files at once (first run, branch switch): one pooled scan.
            final WowScan all = await scanProject(
              c,
              root: root,
              paths: <String>[if (sub != null) p.join(root, sub)],
              cancel: stop,
            );
            // Interrupted: the findings are incomplete, so cache none of them.
            if (all.cancelCode != null) break;
            final Map<String, List<Map<String, dynamic>>> by =
                <String, List<Map<String, dynamic>>>{};
            for (final Map<String, dynamic> f in all.findings) {
              by
                  .putIfAbsent('${f['file']}', () => <Map<String, dynamic>>[])
                  .add(f);
            }
            for (final String f in changed) {
              final List<Map<String, dynamic>> fs =
                  by[f] ?? <Map<String, dynamic>>[];
              cache.store(f, now[f]!, fs);
              after += fs.length;
            }
          } else {
            for (final String f in changed) {
              if (stop.isCancelled) break;
              final List<Map<String, dynamic>> fs = await scanOne(f, stop);
              // A stop during the scan leaves partial findings; caching them
              // would hide the file's real findings from the next run.
              if (stop.isCancelled) break;
              cache.store(f, now[f]!, fs);
              after += fs.length;
            }
          }
          if (stop.isCancelled) break;
          cache.prune(now.keys.toSet());
          cache.save();
          final int tot = total();
          if (last < 0) {
            emit(
              '${_clock(DateTime.now())} watching ${now.length} file(s): $tot finding(s)',
              <String, dynamic>{
                'event': 'start',
                'files': now.length,
                'findings': tot,
              },
            );
          } else {
            final int delta = after - before;
            final String names = changed.isEmpty
                ? '${removed.length} file(s) removed'
                : (changed.length <= 2
                    ? changed.join(', ')
                    : '${changed.take(2).join(', ')} +${changed.length - 2} more');
            emit(
              '${_clock(DateTime.now())} $names: $tot finding(s) in total (${delta >= 0 ? '+' : ''}$delta)',
              <String, dynamic>{
                'event': 'change',
                'changed': changed,
                'removed': removed,
                'findings': tot,
                'delta': delta,
              },
            );
          }
          last = tot;
        } else if (last < 0) {
          emit(
            '${_clock(DateTime.now())} watching ${now.length} file(s): ${total()} finding(s)',
            <String, dynamic>{
              'event': 'start',
              'files': now.length,
              'findings': total(),
            },
          );
          last = total();
        }
        if (maxCycles != null && cycles >= maxCycles) break;
        await Future.any(<Future<void>>[
          Future<void>.delayed(Duration(milliseconds: interval)),
          // Wakes the poll sleep as soon as a stop is requested.
          stop.whenCancelled,
        ]);
      }
    } finally {
      for (final StreamSubscription<ProcessSignal> s in subs) {
        unawaited(s.cancel());
      }
      try {
        cache.save();
      } on FileSystemException {
        // read-only checkout
      }
    }
    return _exitCodeFor(stop);
  }
}
