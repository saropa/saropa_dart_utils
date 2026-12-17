/// Scan engine: file discovery, git filtering, baselines.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import 'cache.dart';
import 'catalog/catalog.dart';
import 'config.dart';
import 'discovery.dart';
import 'fix/journal.dart' show atomicWrite, userOutputPath;
import 'json_access.dart';
import 'nesting_guard.dart';
import 'governor/governor.dart';
import 'progress.dart';
import 'provenance/comments.dart';
import 'match/matcher.dart';
import 'models.dart';

/// Inputs for [runScan] / [runScanAsync].
class ScanOptions {
  const ScanOptions({
    required this.root,
    this.paths = const <String>[],
    this.config = const ScanConfig(),
    this.minConfidence,
    this.changedSince,
    this.baselinePath,
    this.jobs,
    this.useCache = true,
    this.useGitignore = true,
    this.progress,
    this.cancel,
    this.governor,
    this.maxFileBytes = defaultMaxFileBytes,
  });

  final String root;

  /// Files or directories (absolute or relative to [root]); empty = config include / root.
  final List<String> paths;
  final ScanConfig config;
  final double? minConfidence;
  final String? changedSince;
  final String? baselinePath;

  /// Worker isolates for [runScanAsync] (null = cores - 1, 1 = in-process).
  final int? jobs;

  /// Use `.saropa/scan/cache/` ([runScanAsync] only).
  final bool useCache;

  /// Honour `.gitignore` files.
  final bool useGitignore;

  /// Progress sink ([runScanAsync] only).
  final ProgressReporter? progress;

  /// Cooperative cancellation ([runScanAsync] only).
  final CancelToken? cancel;

  /// Resource governor session ([runScanAsync] only): pool size, per-batch
  /// throttling (`--max-cpu`), memory budget (`--max-memory`), polite mode.
  final GovernorSession? governor;

  /// Source files larger than this are skipped with a "skipped: too large" error.
  final int maxFileBytes;

  /// Copy with some fields replaced (keeps new fields from being dropped by wrappers).
  ScanOptions copyWith({
    List<String>? paths,
    String? baselinePath,
    bool clearBaseline = false,
    bool? useCache,
    bool quiet = false,
  }) =>
      ScanOptions(
        root: root,
        paths: paths ?? this.paths,
        config: config,
        minConfidence: minConfidence,
        changedSince: changedSince,
        baselinePath:
            clearBaseline ? null : (baselinePath ?? this.baselinePath),
        jobs: jobs,
        useCache: useCache ?? this.useCache,
        useGitignore: useGitignore,
        progress: quiet ? null : progress,
        cancel: cancel,
        governor: governor,
        maxFileBytes: maxFileBytes,
      );
}

/// Default per-file size cap of the main scan path (bytes).
const int defaultMaxFileBytes = 4 * 1024 * 1024;

/// Bracket nesting deeper than this is skipped (analyzer / ULF recursion protection).

/// Max bracket nesting depth of [src] (cheap linear pass; ignores strings and comments).
int bracketDepth(String src) {
  var d = 0;
  var max = 0;
  for (var i = 0; i < src.length; i++) {
    final c = src.codeUnitAt(i);
    if (c == 0x28 || c == 0x5B || c == 0x7B) {
      if (++d > max) max = d;
    } else if ((c == 0x29 || c == 0x5D || c == 0x7D) && d > 0) {
      d--;
    }
  }
  return max;
}

/// Outcome of a scan.
class ScanResult {
  ScanResult({
    required this.findings,
    required this.filesScanned,
    required this.suppressedByBaseline,
    required this.errors,
    required this.elapsed,
    this.cachedFiles = 0,
    this.prefilteredFiles = 0,
    this.cancelled = false,
    this.cancelReason,
    this.incomplete = false,
  });

  final List<Finding> findings;
  final int filesScanned;
  final int suppressedByBaseline;
  final List<String> errors;
  final Duration elapsed;

  /// Files answered from the cache.
  final int cachedFiles;

  /// Files skipped by the pre-filter (no parse needed).
  final int prefilteredFiles;
  final bool cancelled;
  final String? cancelReason;

  /// True when the memory budget stopped the scan early: results may be incomplete.
  final bool incomplete;
}

/// Default worker count: cores - 1, at least 1.
int defaultJobs() => (Platform.numberOfProcessors - 1).clamp(1, 64);

/// Below this many files, scanning stays in-process.
const int parallelMinFiles = 32;

// Per-file result statuses exchanged with workers.
const int _stHit = 0;
const int _stScanned = 1;
const int _stSkipped = 2;
const int _stError = 3;

class _Env {
  _Env(
    this.root,
    this.severities,
    this.ignoreRules,
    this.minConf, [
    this.maxBytes = defaultMaxFileBytes,
  ]);
  final int maxBytes;
  final String root;
  final Map<String, String> severities;
  final Set<String> ignoreRules;
  final double minConf;
}

/// Processes one file: `[rel, hash, status, payload, note]`. Never throws:
/// any exception or StackOverflowError is turned into an error entry so one
/// pathological file cannot abort the scan. [note] (index 4) is a non-fatal
/// message (syntax errors, partial results) for the errors list.
List<Object?> _processFile(
  CatalogMatcher m,
  _Env env,
  String rel,
  String? cachedHash,
) {
  try {
    final file = File(p.join(env.root, rel));
    // Cap before reading: a multi-GB file must never be loaded.
    final size = file.lengthSync();
    final limit = env.maxBytes < CatalogMatcher.maxSourceChars
        ? env.maxBytes
        : CatalogMatcher.maxSourceChars;
    if (size > limit) {
      return <Object?>[
        rel,
        null,
        _stError,
        '$rel: skipped: too large ($size bytes, limit $limit)',
      ];
    }
    final bytes = file.readAsBytesSync();
    final h = contentHash(bytes);
    if (cachedHash != null && cachedHash == h)
      return <Object?>[rel, h, _stHit, null];
    // Provenance comments `(was: ...)` are blanked (same length/offsets) so a
    // rescan never re-matches the original code quoted inside them.
    final src = maskProvenanceComments(utf8.decode(bytes));
    final nesting = nestingProblem(src);
    if (nesting != null) {
      return <Object?>[
        rel,
        null,
        _stError,
        '$rel: skipped: too deeply nested ($nesting)',
      ];
    }
    if (!m.mayMatchTokens(
      src,
      ignoreRules: env.ignoreRules,
      severities: env.severities,
    )) {
      return <Object?>[rel, h, _stSkipped, const <Map<String, dynamic>>[]];
    }
    final out = m.scanChecked(
      src,
      rel,
      severities: env.severities,
      ignoreRules: env.ignoreRules,
      minConfidence: env.minConf,
    );
    final notes = <String>[
      if (out.error != null) '$rel: ${out.error}',
      if (out.syntaxErrors && out.error == null)
        '$rel: has syntax errors (scanned best-effort)',
    ];
    return <Object?>[
      rel,
      h,
      _stScanned,
      <Map<String, dynamic>>[for (final f in out.findings) f.finding.toJson()],
      notes.isEmpty ? null : notes.join('; '),
    ];
  } on FileSystemException catch (e) {
    return <Object?>[rel, null, _stError, '$rel: ${e.message}'];
  } on FormatException catch (e) {
    return <Object?>[
      rel,
      null,
      _stError,
      '$rel: not valid UTF-8 (${e.message})',
    ];
  } on Object catch (e) {
    // Includes StackOverflowError / analyzer assertion failures.
    var t = e.toString().replaceAll(RegExp(r'\s+'), ' ');
    if (t.length > 160) t = '${t.substring(0, 157)}...';
    return <Object?>[
      rel,
      null,
      _stError,
      '$rel: skipped: scan failed (${e.runtimeType}: $t)',
    ];
  }
}

List<List<Object?>> _processBatch(
  CatalogMatcher m,
  _Env env,
  List<List<Object?>> items,
) =>
    <List<Object?>>[
      for (final it in items)
        _processFile(m, env, it[0]! as String, it[1] as String?),
    ];

/// Worker isolate entry: `[SendPort, catalogJson, root, severities, ignore, minConf]`.
void _workerMain(List<Object?> init) {
  final main = init[0]! as SendPort;
  final catalog = <CatalogEntry>[
    for (final j in init[1]! as List<Object?>)
      CatalogEntry.fromJson((j! as Map).cast<String, dynamic>()),
  ];
  final env = _Env(
    init[2]! as String,
    ((init[3]! as Map).cast<String, String>()),
    ((init[4]! as List).cast<String>()).toSet(),
    init[5]! as double,
    init[6]! as int,
  );
  final matcher = CatalogMatcher(catalog);
  final rp = ReceivePort();
  main.send(rp.sendPort);
  rp.listen((Object? msg) {
    if (msg == null) {
      rp.close();
      return;
    }
    final m = msg as List<Object?>;
    final batchIdx = m[0]! as int;
    final items = (m[1]! as List).cast<List<Object?>>();
    main.send(<Object?>[batchIdx, _processBatch(matcher, env, items)]);
  });
}

/// Applies the low-priority transform and baseline to raw per-file findings.
ScanResult _assemble(
  ScanOptions o,
  List<String> files,
  List<List<Finding>?> perFile,
  List<String> errors,
  Stopwatch sw, {
  int cached = 0,
  int prefiltered = 0,
  CancelToken? cancel,
  bool incomplete = false,
}) {
  final minConf = o.minConfidence ?? o.config.minConfidence;
  final findings = <Finding>[];
  for (var i = 0; i < files.length; i++) {
    final fs = perFile[i];
    if (fs == null) continue;
    if (o.config.lowPriorityMode == 'low' &&
        matchesAny(files[i], o.config.lowPriority)) {
      for (final f in fs) {
        final d = _deprioritise(f, o.config.lowPriorityFactor);
        if (d.confidence >= minConf) findings.add(d);
      }
    } else {
      findings.addAll(fs);
    }
  }
  var suppressed = 0;
  var result = findings;
  if (o.baselinePath != null) {
    final base = loadBaseline(o.baselinePath!);
    // Occurrence-aware keys (computed over ALL findings before filtering): a later
    // identical-shape occurrence is not hidden by the baselined first one.
    final keys = occurrenceFingerprints(findings);
    result = <Finding>[
      for (var i = 0; i < findings.length; i++)
        if (base.contains(keys[i])) ...const <Finding>[] else findings[i],
    ];
    suppressed = findings.length - result.length;
  }
  sw.stop();
  return ScanResult(
    findings: result,
    incomplete: incomplete,
    filesScanned: ((cancel?.isCancelled ?? false) || incomplete)
        ? perFile.where((e) => e != null).length
        : files.length,
    suppressedByBaseline: suppressed,
    errors: errors,
    elapsed: sw.elapsed,
    cachedFiles: cached,
    prefilteredFiles: prefiltered,
    cancelled: cancel?.isCancelled ?? false,
    cancelReason: cancel?.reason,
  );
}

/// Runs the catalog scan in-process, sequentially, without cache or progress.
ScanResult runScan(ScanOptions o, List<CatalogEntry> catalog) {
  final sw = Stopwatch()..start();
  final matcher = CatalogMatcher(catalog);
  final errors = <String>[];
  final files = discoverFiles(o, errors);
  final minConf = o.minConfidence ?? o.config.minConfidence;
  final env = _Env(
    o.root,
    o.config.severities,
    o.config.ignoreRules,
    minConf,
    o.maxFileBytes,
  );
  final perFile = List<List<Finding>?>.filled(files.length, null);
  var pre = 0;
  for (var i = 0; i < files.length; i++) {
    final r = _processFile(matcher, env, files[i], null);
    if (r[2] == _stError) {
      errors.add(r[3]! as String);
    } else {
      if (r[2] == _stSkipped) pre++;
      perFile[i] = _findingsOf(r[3]);
      if (r.length > 4 && r[4] != null) errors.add(r[4]! as String);
    }
  }
  return _assemble(o, files, perFile, errors, sw, prefiltered: pre);
}

List<Finding> _findingsOf(Object? payload) => <Finding>[
      for (final j in (payload as List<Object?>? ?? const <Object?>[]))
        Finding.fromJson((j! as Map).cast<String, dynamic>()),
    ];

/// Runs the catalog scan with cache, isolates, progress and cancellation.
/// Output ordering is deterministic (sorted by file, then position).
Future<ScanResult> runScanAsync(
  ScanOptions o,
  List<CatalogEntry> catalog,
) async {
  final sw = Stopwatch()..start();
  final progress = o.progress ?? ProgressReporter.none();
  final cancel = o.cancel;
  final errors = <String>[];

  progress.beginPhase('discover');
  final files = discoverFiles(o, errors);
  progress.advance('discover', files.length, files.length, force: true);

  final minConf = o.minConfidence ?? o.config.minConfidence;
  final env = _Env(
    o.root,
    o.config.severities,
    o.config.ignoreRules,
    minConf,
    o.maxFileBytes,
  );
  final cache = o.useCache
      ? ScanCache.open(
          o.root,
          catalogKey: catalogHash(catalog),
          configKey: configHash(o.config, minConf),
        )
      : null;

  final n = files.length;
  final perFile = List<List<Finding>?>.filled(n, null);
  var done = 0;
  var cached = 0;
  var pre = 0;
  final gov = o.governor;
  final jobs = gov?.plan.maxJobs ??
      o.jobs ??
      defaultJobs(); // pool ceiling; --jobs N fixes it
  final batchSize =
      n >= parallelMinFiles ? (n / (jobs * 8)).ceil().clamp(8, 64) : 64;
  final batches = <List<List<Object?>>>[];
  for (var i = 0; i < n; i += batchSize) {
    final end = (i + batchSize).clamp(0, n);
    batches.add(<List<Object?>>[
      for (var k = i; k < end; k++)
        <Object?>[files[k], cache?.hashOf(files[k])],
    ]);
  }

  void consume(int batchIdx, List<List<Object?>> results) {
    for (var k = 0; k < results.length; k++) {
      final r = results[k];
      final idx = batchIdx * batchSize + k;
      final rel = r[0]! as String;
      switch (r[2]! as int) {
        case _stHit:
          cached++;
          perFile[idx] = _findingsOf(cache!.lookup(rel)!.findings);
        case _stError:
          errors.add(r[3]! as String);
        default:
          if (r[2] == _stSkipped) pre++;
          final js = (r[3]! as List<Object?>).cast<Map<String, dynamic>>();
          final note = r.length > 4 ? r[4] as String? : null;
          if (note != null) {
            errors.add(note); // never cached: the note must reappear on rescans
          } else {
            cache?.store(rel, r[1]! as String, js);
          }
          perFile[idx] = _findingsOf(js);
      }
    }
    done += results.length;
    progress.advance(
      'scan',
      done,
      n,
      file: results.isEmpty ? null : results.last[0] as String?,
      cached: cached,
    );
  }

  progress.beginPhase('scan', total: n);
  var incomplete = false;
  try {
    if (n < parallelMinFiles || jobs <= 1) {
      final matcher = CatalogMatcher(catalog);
      for (var b = 0; b < batches.length; b++) {
        if (cancel?.isCancelled ?? false) break;
        final batchWatch = Stopwatch()..start();
        consume(b, _processBatch(matcher, env, batches[b]));
        final adv = gov == null
            ? null
            : await gov.onBatch(
                BatchStats(elapsed: batchWatch.elapsed, done: done, total: n),
              );
        if (adv != null) {
          if (adv.stop) {
            incomplete = true;
            break;
          }
          if (adv.sleepMs > 0)
            await Future<void>.delayed(Duration(milliseconds: adv.sleepMs));
        }
        await Future<void>.delayed(Duration.zero); // let signals / timers run
      }
    } else {
      incomplete = await _runPool(
        catalog: catalog,
        env: env,
        batches: batches,
        jobs: jobs,
        cancel: cancel,
        onBatch: consume,
        governor: gov,
        totalFiles: n,
        doneFiles: () => done,
      );
    }
  } finally {
    cache?.save(o.root);
  }
  if (incomplete || (gov?.incomplete ?? false)) {
    incomplete = true;
    errors.add(
      'results may be incomplete (memory budget reached; scanned $done of $n files)',
    );
  }
  errors.sort();
  return _assemble(
    o,
    files,
    perFile,
    errors,
    sw,
    cached: cached,
    prefiltered: pre,
    cancel: cancel,
    incomplete: incomplete,
  );
}

/// Runs the worker pool; returns true when the governor stopped it early (incomplete results).
Future<bool> _runPool({
  required List<CatalogEntry> catalog,
  required _Env env,
  required List<List<List<Object?>>> batches,
  required int jobs,
  required CancelToken? cancel,
  required void Function(int batchIdx, List<List<Object?>> results) onBatch,
  GovernorSession? governor,
  int totalFiles = 0,
  int Function()? doneFiles,
}) async {
  final nWorkers = jobs.clamp(1, batches.length);
  final catalogJson = <Map<String, dynamic>>[
    for (final e in catalog) e.toJson(),
  ];
  final isolates = <Isolate>[];
  final ports = <ReceivePort>[];
  final sends = List<SendPort?>.filled(nWorkers, null);
  final startedAt = List<Stopwatch?>.filled(nWorkers, null);
  final gate = governor == null ? null : WorkerGate(governor);
  final all = Completer<void>();
  var next = 0;
  var completed = 0;
  var stopped = false;

  void finish([Object? error]) {
    if (all.isCompleted) return;
    if (error != null) {
      all.completeError(error);
    } else {
      all.complete();
    }
  }

  // [admitted]: the gate already counted this worker (it was woken from the parked list).
  void feed(int i, {bool admitted = false}) {
    final w = sends[i];
    if (w == null ||
        stopped ||
        (cancel?.isCancelled ?? false) ||
        next >= batches.length) return;
    if (gate != null && !admitted && !gate.admit(i))
      return; // parked until the governor's limit allows it
    final b = next++;
    startedAt[i] = Stopwatch()..start();
    w.send(<Object?>[b, batches[b]]);
  }

  Future<void> handleResult(
    int i,
    int batchIdx,
    List<List<Object?>> results,
  ) async {
    onBatch(batchIdx, results);
    completed++;
    if (completed == batches.length) {
      finish();
      return;
    }
    final adv = governor == null
        ? null
        : await governor.onBatch(
            BatchStats(
              elapsed: startedAt[i]?.elapsed ?? Duration.zero,
              done: doneFiles?.call() ?? 0,
              total: totalFiles,
              busyWorkers: gate?.busy,
            ),
          );
    if (adv != null && adv.stop) {
      stopped = true;
      finish();
      return;
    }
    if (adv != null && adv.sleepMs > 0)
      await Future<void>.delayed(Duration(milliseconds: adv.sleepMs));
    final wake = gate?.done() ?? const <int>[];
    feed(i);
    for (final w in wake) {
      feed(w, admitted: true);
    }
  }

  for (var i = 0; i < nWorkers; i++) {
    final rp = ReceivePort();
    ports.add(rp);
    final idx = i;
    rp.listen((Object? msg) {
      if (msg is SendPort) {
        sends[idx] = msg;
        feed(idx);
      } else if (msg is List && msg.length == 2 && msg[0] is int) {
        unawaited(
          handleResult(
            idx,
            msg[0] as int,
            (msg[1]! as List).cast<List<Object?>>(),
          ).catchError((Object e) => finish(e)),
        );
      } else if (msg is List && msg.length == 2 && msg[0] is String) {
        finish(StateError('scan worker failed: ${msg[0]}'));
      }
    });
    isolates.add(
      await Isolate.spawn(
          _workerMain,
          <Object?>[
            rp.sendPort,
            catalogJson,
            env.root,
            env.severities,
            env.ignoreRules.toList(),
            env.minConf,
            env.maxBytes,
          ],
          onError: rp.sendPort),
    );
  }
  await governor?.workersSpawned(); // lowers the new threads' priority
  if (cancel != null) {
    unawaited(cancel.whenCancelled.then((_) => finish()));
  }
  try {
    await all.future;
  } finally {
    for (final i in isolates) {
      i.kill(priority: Isolate.immediate);
    }
    for (final rp in ports) {
      rp.close();
    }
  }
  return stopped;
}

/// Relative (`/`) paths of the `.dart` files to scan.
List<String> discoverFiles(ScanOptions o, List<String> errors) {
  final root = p.normalize(p.absolute(o.root));
  final excludes = GlobSet(o.config.exclude);
  final lowGlobs = GlobSet(o.config.lowPriority);
  final skipLow = o.config.lowPriorityMode == 'skip';
  bool skip(String rel) => skipLow && lowGlobs.matches(rel);

  final starts = <String>[];
  if (o.paths.isNotEmpty) {
    starts.addAll(o.paths);
  } else if (o.config.include.isNotEmpty) {
    for (final inc in o.config.include) {
      if (Directory(p.join(root, inc)).existsSync() ||
          File(p.join(root, inc)).existsSync()) starts.add(inc);
    }
  } else {
    starts.add(root);
  }
  var list = walkDartFiles(
    root: root,
    starts: starts,
    excludes: excludes,
    useGitignore: o.useGitignore,
    excludeWorktrees: o.config.excludeWorktrees,
    skipFile: skip,
    errors: errors,
  );
  if (o.changedSince != null) {
    final changed = gitChangedFiles(root, o.changedSince!, errors);
    if (changed != null) list = list.where(changed.contains).toList();
  }
  return list;
}

/// Files changed since [ref] (committed diff + working tree + untracked),
/// relative to [root] with `/` separators; null when git fails.
Set<String>? gitChangedFiles(String root, String ref, List<String> errors) {
  // `-z`: NUL-separated, unquoted paths (non-ASCII names are not octal-escaped).
  List<String> run(List<String> args) {
    final r = Process.runSync(
      'git',
      <String>[
        '-c',
        'core.fsmonitor=false',
        '-c',
        'core.hooksPath=/dev/null',
        '-c',
        'diff.external=',
        '-c',
        'core.quotepath=off',
        ...args,
      ],
      workingDirectory: root,
      stdoutEncoding: utf8,
    );
    if (r.exitCode != 0)
      throw StateError('git ${args.join(' ')}: ${(r.stderr as String).trim()}');
    return (r.stdout as String)
        .split('\u0000')
        .where((s) => s.isNotEmpty)
        .toList();
  }

  try {
    // The ref must never be read by git as an option (`--output=FILE` would overwrite files).
    if (ref.isEmpty ||
        ref.startsWith('-') ||
        ref.contains('\n') ||
        ref.contains('\u0000')) {
      throw StateError('invalid ref "$ref"');
    }
    final names = <String>{
      ...run(<String>[
        'diff',
        '--name-only',
        '-z',
        '--relative',
        '--end-of-options',
        ref,
        '--',
      ]),
      ...run(<String>['ls-files', '-z', '--others', '--exclude-standard']),
    };
    return names;
  } on Object catch (e) {
    errors.add('--changed-since failed: $e');
    return null;
  }
}

/// Fingerprints stored in a baseline file.
Set<String> loadBaseline(String path) {
  final f = File(path);
  if (!f.existsSync()) return <String>{};
  final j = jsonDecode(f.readAsStringSync());
  final list = j is Map
      ? (jsonOpt<List<dynamic>>(j, 'fingerprints') ?? <dynamic>[])
      : (j as List<dynamic>);
  return list.map((e) => '$e').toSet();
}

/// Writes a baseline of [findings].
///
/// With [root] the real path must stay inside the project root and may not
/// traverse a symlink (throws [UnsafePathException], a [FileSystemException]).
void writeBaseline(String path, List<Finding> findings, {String? root}) {
  final fps = occurrenceFingerprints(findings).toSet().toList()..sort();
  final text = '${const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
        'version': 1,
        'fingerprints': fps
      })}\n';
  final target = root == null ? path : userOutputPath(root, p.absolute(path));
  Directory(p.dirname(target)).createSync(recursive: true);
  atomicWrite(target, utf8.encode(text));
}

/// Low-priority view of [f]: info severity, scaled confidence, fixes need review.
Finding _deprioritise(Finding f, double factor) {
  final fix = f.fix;
  return Finding(
    kind: f.kind,
    ruleId: f.ruleId,
    file: f.file,
    range: f.range,
    severity: 'info',
    message: '${f.message} (low priority: test/example code)',
    snippet: f.snippet,
    hash: f.hash,
    fix: fix == null || fix.safety != 'safe'
        ? fix
        : Fix(safety: 'review', edits: fix.edits, addImports: fix.addImports),
    related: f.related,
    confidence: f.confidence * factor,
    // Low priority changes ranking, not the reason the rule exists.
    why: f.why,
  );
}
