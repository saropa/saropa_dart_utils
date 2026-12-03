/// `saropa_scan watch`: poll for changes, rescan only changed files.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../models.dart' as m;
import '../report/report.dart' show toolVersion;
import '../runner_api.dart';
import '../scan.dart';
import '../wow/incremental_cache.dart';
import 'wow_support.dart';
import '../signals.dart';
import '../state_dir.dart';

String _clock(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}';

/// `saropa_scan watch [path] [--interval ms]`.
class WatchCommand implements SubcommandRunner {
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
    if (interval < 50)
      throw const FormatException(
        '--interval must be an integer >= 50 (milliseconds)',
      );
    final String? maxStr = args['max-cycles'] as String?;
    final int? maxCycles = maxStr == null ? null : int.tryParse(maxStr);
    if (maxStr != null && (maxCycles == null || maxCycles < 1))
      throw const FormatException('--max-cycles must be a positive integer');
    final String? target = targetPath(args);
    final String? sub = target != null && !p.equals(target, root)
        ? p.relative(target, from: root).replaceAll(r'\', '/')
        : null;
    final bool json = args['json'] == true;
    final cfg = configFor(root, c);

    bool stop = false;
    final Completer<void> stopped = Completer<void>();
    void requestStop() {
      stop = true;
      if (!stopped.isCompleted) stopped.complete();
    }

    // Shared helper: ends the watch loop cleanly on SIGINT (and SIGTERM where the
    // host supports it), and never fails the command if a signal is unwatchable.
    final List<StreamSubscription<ProcessSignal>> subs =
        watchStopSignals((_) => requestStop());
    unawaited(c.cancel?.whenCancelled.then((_) => requestStop()));

    final IncrementalCache cache = IncrementalCache(
      stateUsable(root, 'watch_cache.json')
          ? p.join(root, '.saropa_scan', 'watch_cache.json')
          : p.join(
              Directory.systemTemp.createTempSync('saropa_watch_').path,
              'watch_cache.json',
            ),
      fingerprint: 'v$toolVersion:${c.catalog.length}',
    )..load();

    Future<List<Map<String, dynamic>>> scanOne(String rel) async {
      final ScanResult r = await runScanAsync(
        ScanOptions(
          root: root,
          paths: <String>[p.join(root, rel)],
          config: cfg,
          jobs: 1,
          useCache: false,
          useGitignore: c.useGitignore,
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
      while (!stop) {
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
            );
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
              if (stop) break;
              final List<Map<String, dynamic>> fs = await scanOne(f);
              cache.store(f, now[f]!, fs);
              after += fs.length;
            }
          }
          if (stop) break;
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
          stopped.future,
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
    return stop ? 130 : 0;
  }
}
