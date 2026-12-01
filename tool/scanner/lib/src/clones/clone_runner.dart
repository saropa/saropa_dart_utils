/// Entry point for clone detection: walks a tree, extracts, clusters, emits.
library;

import 'dart:io';
import 'dart:isolate';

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
  }) async {
    final clusters = await detectClusters(
      root: root,
      minStatements: minStatements,
      minOccurrences: minOccurrences,
      similarity: similarity,
      exclude: exclude,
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
  }) async {
    final patterns = [...defaultCloneExcludes, ...exclude]
        .map(globToRegExp)
        .toList(growable: false);
    final rootDir = Directory(root);
    final rootPath = rootDir.absolute.path;
    final rels = <String>[];
    await for (final e in rootDir.list(recursive: true, followLinks: false)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      var rel = e.absolute.path.substring(rootPath.length);
      rel = rel.replaceAll(r'\', '/');
      if (rel.startsWith('/')) rel = rel.substring(1);
      if (patterns.any((p) => p.hasMatch(rel))) continue;
      rels.add(rel);
    }
    rels.sort();

    final sw = Stopwatch()..start();
    final units = <String, FileUnit>{};
    final nJobs = jobs ?? (Platform.numberOfProcessors.clamp(1, 8));
    if (nJobs <= 1 || rels.length < 64) {
      for (final r in rels) {
        final u = _extractOne(rootPath, r, minStatements);
        if (u != null) units[r] = u;
      }
    } else {
      final chunks = <List<String>>[];
      final size = (rels.length / nJobs).ceil();
      for (var i = 0; i < rels.length; i += size) {
        chunks.add(
            rels.sublist(i, i + size > rels.length ? rels.length : i + size));
      }
      final results = await Future.wait(chunks.map((chunk) => Isolate.run(() {
            final out = <FileUnit>[];
            for (final r in chunk) {
              final u = _extractOne(rootPath, r, minStatements);
              if (u != null) out.add(u);
            }
            return out;
          })));
      for (final list in results) {
        for (final u in list) {
          units[u.path] = u;
        }
      }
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
    final clusters = detector.detect(units);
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

FileUnit? _extractOne(String rootPath, String rel, int minStatements) {
  try {
    final src = File('$rootPath/$rel').readAsStringSync();
    return extractFile(rel, src, minStatements: minStatements);
  } on Object {
    return null;
  }
}
