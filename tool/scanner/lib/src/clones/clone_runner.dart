/// Entry point for clone detection: walks a tree, extracts, clusters, emits.
library;

import 'dart:io';
import 'dart:isolate';

import '../metrics/metrics.dart';
import '../models.dart' show Range;
import 'anti_unifier.dart';
import 'block_extractor.dart';
import 'clone_detector.dart';
import 'clone_models.dart';
import 'finding_builder.dart';

const List<String> defaultCloneExcludes = <String>[
  '**/.dart_tool/**',
  '**/.git/**',
  '**/build/**',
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
  int blocks = 0;
  int candidatePairs = 0;
  int clusters = 0;
  Duration extract = Duration.zero;
  Duration cluster = Duration.zero;
}

class CloneRunner {
  CloneRunner({this.jobs});

  /// Parallel extraction isolates (null = auto, 1 = sequential).
  final int? jobs;
  final CloneRunStats stats = CloneRunStats();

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
  }) async {
    final clusters = await detectClusters(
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
  }) async {
    final patterns = [...defaultCloneExcludes, ...exclude]
        .map(globToRegExp)
        .toList(growable: false);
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
        chunks.add(rels.sublist(
            i, i + batchSize > rels.length ? rels.length : i + batchSize));
      }
      final results = List<List<FileUnit>?>.filled(chunks.length, null);
      var next = 0;
      Future<void> lane() async {
        while (next < chunks.length && !(isCancelled?.call() ?? false)) {
          final idx = next++;
          final chunk = chunks[idx];
          results[idx] = await _extractInIsolate(rootPath, chunk, minStatements);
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
    final detector =
        CloneDetector(minOccurrences: minOccurrences, similarity: similarity);
    onProgress?.call('clones', 0, 1, null);
    var clusters = detector.detect(units);
    if (complexityWeight) clusters = applyComplexityWeight(clusters, units);
    onProgress?.call('clones', 1, 1, null);
    for (final c in clusters) {
      c.suggestion = suggestUtil(c, units);
    }
    stats
      ..cluster = sw.elapsed
      ..candidatePairs = detector.lastCandidatePairs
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
                  endCol: r.endCol))
          .weight;
    }
    weighted.add((c, c.score * (sum / c.blocks.length)));
  }
  // Stable: ties keep the detector's order.
  final order = List<int>.generate(weighted.length, (i) => i)
    ..sort((a, b) {
      final d = weighted[b].$2.compareTo(weighted[a].$2);
      return d != 0 ? d : a.compareTo(b);
    });
  return <CloneCluster>[
    for (var i = 0; i < order.length; i++)
      CloneCluster(
        id: 'clone-${(i + 1).toString().padLeft(3, '0')}',
        blocks: weighted[order[i]].$1.blocks,
        nearMiss: weighted[order[i]].$1.nearMiss,
        similarity: weighted[order[i]].$1.similarity,
      )..score = weighted[order[i]].$2,
  ];
}

FileUnit? _extractOne(String rootPath, String rel, int minStatements) {
  try {
    final src = File('$rootPath/$rel').readAsStringSync();
    return extractFile(rel, src, minStatements: minStatements);
  } on Object {
    return null;
  }
}

Future<List<FileUnit>> _extractInIsolate(String rootPath, List<String> chunk, int minStatements) =>
    Isolate.run(() {
      final out = <FileUnit>[];
      for (final r in chunk) {
        final u = _extractOne(rootPath, r, minStatements);
        if (u != null) out.add(u);
      }
      return out;
    });
