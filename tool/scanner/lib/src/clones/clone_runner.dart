/// Entry point for clone detection: walks a tree, extracts, clusters, emits.
library;

import 'dart:io';
import 'dart:isolate';

import '../metrics/metrics.dart';
import '../nesting_guard.dart';
import '../models.dart' show Range;
import 'anti_unifier.dart';
import 'block_extractor.dart';
import 'clone_detector.dart';
import 'clone_models.dart';
import 'finding_builder.dart';
import 'noise/noise_stats.dart';
import 'similarity/explain.dart' show PairExplanation, explainBlocks;
import 'similarity/graph.dart';
import 'similarity/options.dart';
import 'similarity/stable_ids.dart';
import 'similarity/subsume.dart';

/// Same 4 MiB default as the plain scan (`--max-file-bytes`).
const int defaultCloneMaxFileBytes = 4 * 1024 * 1024;

const List<String> defaultCloneExcludes = <String>[
  '**/.dart_tool/**',
  '**/.git/**',
  '**/build/**',
  '**/.saropa/scan/**',
  // Pre-2.4 state dir (kept until migrated).
  '**/.saropa_scan/**',
  '**/node_modules/**',
  '**/*.g.dart',
  '**/*.freezed.dart',
];

/// Converts a glob (`**`, `*`, `?`) to a regex over `/`-separated paths.
RegExp globToRegExp(String glob) {
  final sb = StringBuffer('^');
  for (var i = 0; i < glob.length; i++) {
    final c = glob[i];
    if (c == '*') {
      if (i + 1 < glob.length && glob[i + 1] == '*') {
        i++;
        if (i + 1 < glob.length && glob[i + 1] == '/') {
          i++;
          sb.write('(?:.*/)?');
        } else {
          sb.write('.*');
        }
      } else {
        sb.write('[^/]*');
      }
    } else if (c == '?') {
      sb.write('[^/]');
    } else {
      sb.write(RegExp.escape(c));
    }
  }
  sb.write(r'$');
  return RegExp(sb.toString());
}

/// Timing / size info of the last run.
class CloneRunStats {
  int files = 0;

  /// Files not read because they exceed `maxFileBytes` ("skipped: too large").
  final List<String> skippedLarge = <String>[];
  int blocks = 0;
  int candidatePairs = 0;
  int clusters = 0;
  NoiseStats noise = NoiseStats();
  Duration extract = Duration.zero;
  Duration cluster = Duration.zero;
}

class CloneRunner {
  CloneRunner({this.jobs});

  /// Parallel extraction isolates (null = auto, 1 = sequential).
  final int? jobs;
  final CloneRunStats stats = CloneRunStats();

  /// Graph and every cluster (roots and explained children) of the last run.
  SimilarityGraph? lastGraph;
  List<CloneCluster> lastAll = const <CloneCluster>[];

  /// Detects clones under [root]; returns Findings as JSON maps.
  Future<List<Map<String, dynamic>>> run({
    required String root,
    int minStatements = 6,
    int minOccurrences = 3,
    double similarity = 0.85,
    List<String> exclude = const <String>[],
    int relatedLimit = 10,
    List<String>? files,
    bool complexityWeight = true,
    void Function(String phase, int done, int total, String? file)? onProgress,
    bool Function()? isCancelled,
    CloneOptions? options,
    String? graphPath,
    String? registryPath,
    double? graphFloor,
  }) async {
    final clusters = await detectClusters(
      options: options,
      graphPath: graphPath,
      registryPath: registryPath,
      graphFloor: graphFloor,
      root: root,
      minStatements: minStatements,
      minOccurrences: minOccurrences,
      similarity: similarity,
      exclude: exclude,
      files: files,
      complexityWeight: complexityWeight,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
    return buildFindings(clusters.$1, clusters.$2, relatedLimit: relatedLimit);
  }

  /// Cluster counts per similarity threshold in `[from, to]`, computed from
  /// the persisted graph at [graphPath] (re-used when it can serve [options]
  /// and its floor is <= [from]; otherwise one scan builds and saves it).
  /// Re-thresholding never re-extracts or re-verifies pairs.
  Future<List<SweepRow>> sweep({
    required String root,
    double from = 0.6,
    double to = 0.95,
    double step = 0.05,
    CloneOptions? options,
    String? graphPath,
    List<String> exclude = const <String>[],
    List<String>? files,
    bool Function()? isCancelled,
  }) async {
    final o = options ?? CloneOptions.legacy();
    SimilarityGraph? g;
    if (graphPath != null) {
      final cached = SimilarityGraph.load(graphPath);
      if (cached != null &&
          cached.buildKey == '${o.buildKey}|mt${o.minTokens}' &&
          from >= cached.floor - 1e-9) {
        g = cached;
      }
    }
    if (g == null) {
      await detectClusters(
        root: root,
        options: o.copyWith(
          similarity: from < o.similarity ? from : o.similarity,
        ),
        exclude: exclude,
        files: files,
        graphPath: graphPath,
        graphFloor: from,
        complexityWeight: false,
        isCancelled: isCancelled,
      );
      g = lastGraph;
    }
    if (g == null) return const <SweepRow>[];
    final graph = g;
    return sweepGraph(
      graph,
      o,
      from: from,
      to: to,
      step: step,
      reduce: (cl) => subsumeClusters([
        for (final c in cl)
          if (c.interest >= o.minInterest) c,
      ], o),
    );
  }

  /// Explains why two code locations are (not) similar. [a] and [b] are
  /// `path:line` (paths relative to [root]); the smallest function or
  /// statement-list block containing each line is compared.
  Future<PairExplanation?> explainPair({
    required String root,
    required String a,
    required String b,
    CloneOptions? options,
  }) async {
    final o = options ?? CloneOptions.legacy();
    (FileUnit, CloneBlock)? pick(String spec) {
      final i = spec.lastIndexOf(':');
      if (i <= 0) return null;
      final rel = spec.substring(0, i).replaceAll(r'\', '/');
      final line = int.tryParse(spec.substring(i + 1));
      if (line == null) return null;
      final u = _extractOne(Directory(root).absolute.path, rel, 1);
      if (u == null) return null;
      CloneBlock? best;
      for (final blk in u.blocks) {
        if (blk.kind == BlockKind.expression) continue;
        if (blk.range.startLine > line || blk.range.endLine < line) continue;
        if (best == null || blk.tokenCount < best.tokenCount) best = blk;
      }
      return best == null ? null : (u, best);
    }

    final pa = pick(a), pb = pick(b);
    if (pa == null || pb == null) return null;
    return explainBlocks(pa.$1, pa.$2, pb.$1, pb.$2, o);
  }

  /// Like [run] but returns clusters (with suggestions) and file units.
  Future<(List<CloneCluster>, Map<String, FileUnit>)> detectClusters({
    required String root,
    int minStatements = 6,
    int minOccurrences = 3,
    double similarity = 0.85,
    List<String> exclude = const <String>[],
    List<String>? files,
    bool complexityWeight = true,
    void Function(String phase, int done, int total, String? file)? onProgress,
    bool Function()? isCancelled,
    CloneOptions? options,
    String? graphPath,
    String? registryPath,
    double? graphFloor,
    int maxFileBytes = defaultCloneMaxFileBytes,
  }) async {
    // A resolved option set (preset + overrides) supersedes the legacy knobs.
    final o = options ??
        CloneOptions.legacy(
          minStatements: minStatements,
          minOccurrences: minOccurrences,
          similarity: similarity,
        );
    minStatements = o.minStatements;
    final patterns = [
      ...defaultCloneExcludes,
      ...exclude,
    ].map(globToRegExp).toList(growable: false);
    final rootDir = Directory(root);
    final rootPath = rootDir.absolute.path;
    final rels = <String>[];
    if (files != null) {
      // Caller already applied excludes / .gitignore (paths relative to root).
      rels.addAll(files);
    } else {
      await for (final e in rootDir.list(recursive: true, followLinks: false)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        var rel = e.absolute.path.substring(rootPath.length);
        rel = rel.replaceAll(r'\', '/');
        if (rel.startsWith('/')) rel = rel.substring(1);
        if (patterns.any((p) => p.hasMatch(rel))) continue;
        rels.add(rel);
      }
    }
    rels.sort();
    // A huge file would take seconds and gigabytes to tokenize: skip it before reading.
    stats.skippedLarge.clear();
    rels.removeWhere((r) {
      try {
        if (File('$rootPath/$r').lengthSync() <= maxFileBytes) return false;
      } on Object {
        return false;
      }
      stats.skippedLarge.add(r);
      return true;
    });
    onProgress?.call('extract', 0, rels.length, null);

    final sw = Stopwatch()..start();
    final units = <String, FileUnit>{};
    final nJobs = jobs ?? (Platform.numberOfProcessors.clamp(1, 8));
    var doneFiles = 0;
    if (nJobs <= 1 || rels.length < 64) {
      for (final r in rels) {
        if (isCancelled?.call() ?? false) break;
        final u = _extractOne(rootPath, r, minStatements);
        if (u != null) units[r] = u;
        doneFiles++;
        if (doneFiles % 16 == 0 || doneFiles == rels.length) {
          onProgress?.call('extract', doneFiles, rels.length, r);
          await Future<void>.delayed(Duration.zero);
        }
      }
    } else {
      // Batches of files, at most nJobs isolates in flight, merged in order.
      final batchSize = (rels.length / (nJobs * 4)).ceil().clamp(8, 128);
      final chunks = <List<String>>[];
      for (var i = 0; i < rels.length; i += batchSize) {
        chunks.add(
          rels.sublist(
            i,
            i + batchSize > rels.length ? rels.length : i + batchSize,
          ),
        );
      }
      final results = List<List<FileUnit>?>.filled(chunks.length, null);
      var next = 0;
      Future<void> lane() async {
        while (next < chunks.length && !(isCancelled?.call() ?? false)) {
          final idx = next++;
          final chunk = chunks[idx];
          results[idx] = await _extractInIsolate(
            rootPath,
            chunk,
            minStatements,
          );
          doneFiles += chunk.length;
          onProgress?.call('extract', doneFiles, rels.length, chunk.last);
        }
      }

      await Future.wait(<Future<void>>[for (var i = 0; i < nJobs; i++) lane()]);
      for (final list in results) {
        if (list == null) continue;
        for (final u in list) {
          units[u.path] = u;
        }
      }
    }
    if (isCancelled?.call() ?? false) {
      return (<CloneCluster>[], units);
    }
    stats
      ..files = units.length
      ..extract = sw.elapsed
      ..blocks = units.values.fold<int>(0, (a, u) => a + u.blocks.length);

    sw
      ..reset()
      ..start();
    final graphFile = graphPath;
    final detector = CloneDetector(
      minOccurrences: o.minOccurrences,
      similarity: o.similarity,
      options: o,
      graphFloor: graphFloor,
      registry:
          registryPath == null ? null : ClusterRegistry.load(registryPath),
    );
    onProgress?.call('clones', 0, 1, null);
    SimilarityGraph? cached;
    if (graphFile != null) {
      final g = SimilarityGraph.load(graphFile);
      final key = '${o.buildKey}|mt${o.minTokens}';
      if (g != null &&
          g.buildKey == key &&
          g.digest == CloneDetector.digestOf(units) &&
          (graphFloor ?? o.similarity) >= g.floor - 1e-9) {
        cached = g;
      }
    }
    var clusters = detector.detect(units, graph: cached);
    if (graphFile != null && cached == null)
      detector.lastGraph?.save(graphFile);
    if (registryPath != null) detector.lastRegistry?.save(registryPath);
    lastGraph = detector.lastGraph;
    lastAll = detector.lastAll;
    if (complexityWeight) clusters = applyComplexityWeight(clusters, units);
    onProgress?.call('clones', 1, 1, null);
    for (final c in clusters) {
      c.suggestion = suggestUtil(c, units);
    }
    stats
      ..cluster = sw.elapsed
      ..candidatePairs = detector.lastCandidatePairs
      ..noise = detector.lastNoise
      ..clusters = clusters.length;
    return (clusters, units);
  }
}

/// Multiplies each cluster's ROI score by the mean complexity weight
/// (`1 + log2(cyclomatic)`, see `MetricsIndex`) of its members, then re-ranks
/// and renumbers the ids. Only files that hold a cluster member are parsed.
/// Weights are >= 1, so a cluster never ranks lower than without the weight.
List<CloneCluster> applyComplexityWeight(
  List<CloneCluster> clusters,
  Map<String, FileUnit> units,
) {
  if (clusters.isEmpty) return clusters;
  final index = MetricsIndex();
  final needed = <String>{
    for (final c in clusters)
      for (final b in c.blocks) b.file,
  };
  for (final f in needed) {
    final u = units[f];
    if (u == null) continue;
    index.add(analyzeMetrics(file: f, source: u.source));
  }
  final weighted = <(CloneCluster, double)>[];
  for (final c in clusters) {
    var sum = 0.0;
    for (final b in c.blocks) {
      final r = b.range;
      sum += index
          .complexityOf(
            b.file,
            Range(
              startLine: r.startLine,
              startCol: r.startCol,
              endLine: r.endLine,
              endCol: r.endCol,
            ),
          )
          .weight;
    }
    weighted.add((c, c.score * (sum / c.blocks.length)));
  }
  // Stable: ties keep the detector's order. Clusters are updated in place so
  // parent / children links and stable ids survive.
  final order = List<int>.generate(weighted.length, (i) => i)
    ..sort((a, b) {
      final d = weighted[b].$2.compareTo(weighted[a].$2);
      return d != 0 ? d : a.compareTo(b);
    });
  final out = <CloneCluster>[];
  for (final i in order) {
    weighted[i].$1.score = weighted[i].$2;
    out.add(weighted[i].$1);
  }
  assignRankIds(out);
  return out;
}

FileUnit? _extractOne(String rootPath, String rel, int minStatements) {
  try {
    final src = File('$rootPath/$rel').readAsStringSync();
    // Hostile, extremely deep sources would overflow the recursive passes: skip them.
    if (nestingProblem(src) != null) return null;
    return extractFile(
      rel,
      src,
      minStatements: minStatements,
      emitWindows: false,
    );
  } on Object {
    return null;
  }
}

Future<List<FileUnit>> _extractInIsolate(
  String rootPath,
  List<String> chunk,
  int minStatements,
) =>
    Isolate.run(() {
      final out = <FileUnit>[];
      for (final r in chunk) {
        final u = _extractOne(rootPath, r, minStatements);
        if (u != null) out.add(u);
      }
      return out;
    });
