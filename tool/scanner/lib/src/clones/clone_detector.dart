/// Clusters candidate blocks into clones: hash buckets (exact tier), an
/// inverted winnowing index verified by banded token-LCS (near-miss tier) and
/// a gap-tolerant statement-run finder feed one similarity graph; leader /
/// medoid clustering, parent-explains-child subsumption, interestingness and
/// stable ids turn it into ranked clusters. No all-pairs comparison.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'block_extractor.dart';
import 'clone_models.dart';
import 'hashing.dart';
import 'noise/noise.dart';
import 'similarity/abstraction.dart';
import 'similarity/graph.dart';
import 'similarity/interest.dart';
import 'similarity/options.dart';
import 'similarity/run_finder.dart';
import 'similarity/stable_ids.dart';
import 'similarity/subsume.dart';
import 'similarity/verify.dart';

const Set<String> _boilerplateNames = <String>{
  '==',
  'hashCode',
  'toString',
  'copyWith',
  'toJson',
  'fromJson',
  'toMap',
  'fromMap',
  'operator',
};

/// Detects and ranks clone clusters over extracted files.
class CloneDetector {
  CloneDetector({
    this.minOccurrences = 3,
    this.similarity = 0.85,
    this.k = 12,
    this.w = 8,
    this.postingCap = 40,
    this.maxPosting = 1500,
    this.neighbourWindow = 4,
    this.maxClusterSize = 60,
    this.boilerplateOccurrences = 25,
    this.boilerplateMaxTokens = 40,
    CloneOptions? options,
    this.graphFloor,
    this.registry,
  }) : options = options ??
            // A detector built without explicit options is the raw engine
            // (used by callers that cluster test code on purpose): noise
            // filters belong to the product option set.
            CloneOptions.legacy(
              minOccurrences: minOccurrences,
              similarity: similarity,
            ).copyWith(noiseFilters: false);

  /// Resolved knobs (a preset, or the legacy defaults).
  final CloneOptions options;

  /// Lowest similarity stored in the graph (default: `options.similarity`).
  /// Set lower to allow `sweep` / re-thresholding without a rescan.
  final double? graphFloor;

  /// Previous run's id registry (stable cluster ids); null = fresh ids.
  final ClusterRegistry? registry;

  /// Hard cap on near-miss cluster membership (bounds cluster diameter).
  final int maxClusterSize;

  /// A cluster with at least this many occurrences whose average size is
  /// below [boilerplateMaxTokens] tokens is an idiom / boilerplate (a quick-fix
  /// tail, a guard expression), not an extractable clone, and is dropped.
  final int boilerplateOccurrences;
  final int boilerplateMaxTokens;

  final int minOccurrences;
  final double similarity;
  final int k;
  final int w;

  /// Fingerprints present in more than this many blocks are ignored when
  /// generating candidate pairs (keeps the index linear-ish).
  final int postingCap;

  /// Fingerprints in more than this many blocks (boilerplate) are skipped.
  final int maxPosting;

  /// Neighbour window used for postings larger than [postingCap].
  final int neighbourWindow;

  /// Candidate pair count of the last pass (for benchmarks).
  int lastCandidatePairs = 0;

  /// The graph of the last [detect] / [buildGraph].
  SimilarityGraph? lastGraph;

  /// Every cluster of the last [detect] (roots and explained children).
  List<CloneCluster> lastAll = const <CloneCluster>[];

  /// Id registry after the last [detect] (persist it for stable ids).
  ClusterRegistry? lastRegistry;

  /// What the noise filters removed in the last [detect] (`--why-filtered`).
  NoiseStats lastNoise = NoiseStats();

  /// Files the cluster-level filters inspect (set by [detect]).
  Map<String, FileUnit> _files = const <String, FileUnit>{};

  CloneOptions get _o => options;

  double get floor => graphFloor ?? _o.similarity;

  /// Content digest used to validate a persisted graph.
  static String digestOf(Map<String, FileUnit> files) {
    final keys = files.keys.toList()..sort();
    final sb = StringBuffer();
    for (final k in keys) {
      sb.write('$k:${sha1.convert(utf8.encode(files[k]!.source))}\n');
    }
    return sha1.convert(utf8.encode(sb.toString())).toString();
  }

  List<CloneCluster> detect(
    Map<String, FileUnit> files, {
    SimilarityGraph? graph,
  }) {
    final nf = NoiseFilter(_o);
    lastNoise = nf.stats;
    final kept = nf.filterFiles(files);
    _files = kept;
    // The digest covers ALL files so a persisted graph stays valid whatever
    // the filters dropped (the filter settings are part of its build key).
    final g = graph ?? buildGraph(kept, digestFiles: files);
    lastGraph = g;
    return clusterGraph(g, noise: nf);
  }

  /// Turns a graph (fresh or persisted) into ranked, de-duplicated clusters.
  List<CloneCluster> clusterGraph(SimilarityGraph g, {NoiseFilter? noise}) {
    final o = _o;
    final nf = noise ?? NoiseFilter(_o, lastNoise);
    final raw = clustersFromGraph(
      g,
      o,
      maxClusterSize: maxClusterSize,
    ).where((c) => c.interest >= o.minInterest).toList();
    nf.stats.clustersSeen = raw.length;
    var cl = raw
        .where(
          (c) =>
              nf.clusterVerdict(c, _files) == null &&
              (o.noiseFilters || !_isBoilerplate(c)),
        )
        .toList();
    nf.stats.clustersKept = cl.length;
    for (final c in cl) {
      c.rawScore = c.occurrences * c.avgTokens * c.distinctFiles;
      c.score = c.rawScore * (0.5 + c.interest);
    }
    final roots = subsumeClusters(cl, o);
    int cmp(CloneCluster a, CloneCluster b) {
      final d = b.score.compareTo(a.score);
      if (d != 0) return d;
      final f = a.blocks.first.file.compareTo(b.blocks.first.file);
      return f != 0
          ? f
          : a.blocks.first.offset.compareTo(b.blocks.first.offset);
    }

    roots.sort(cmp);
    assignRankIds(roots);
    final all = <CloneCluster>[];
    void collect(CloneCluster c) {
      all.add(c);
      for (final ch in c.children) {
        collect(ch);
      }
    }

    for (final r in roots) {
      collect(r);
    }
    lastAll = all;
    lastRegistry = assignStableIds(all, registry);
    return roots;
  }

  bool _isBoilerplate(CloneCluster c) =>
      c.occurrences >= boilerplateOccurrences &&
      c.avgTokens < boilerplateMaxTokens;

  // ---- graph construction -------------------------------------------------

  SimilarityGraph buildGraph(
    Map<String, FileUnit> files, {
    Map<String, FileUnit>? digestFiles,
  }) {
    final o = _o;
    final g = SimilarityGraph(
      floor: floor,
      buildKey: '${o.buildKey}|mt${o.minTokens}',
      digest: digestOf(digestFiles ?? files),
    );
    final nodeOf = Map<CloneBlock, int>.identity();
    int node(CloneBlock b) => nodeOf.putIfAbsent(b, () {
          final u = files[b.file]!;
          final name = b.enclosingName ?? '';
          return g.addNode(
            GraphNode(
              b,
              b.tokenCount,
              interest: interestOf(u.tokens, b.tokStart, b.tokEnd),
              boilerplate: b.kind == BlockKind.function &&
                  _boilerplateNames.contains(name),
              isTest: isTestPath(u.path),
            ),
          );
        });

    final abs = Abstraction(
      level: o.effectiveLevel,
      ignoreLiterals: o.ignoreLiterals,
      ignoreIdentifiers: o.ignoreIdentifiers,
    );

    // Exact tier: buckets of whole units (windows are the run finder's job).
    final cands = <CloneBlock>[];
    for (final f in files.values) {
      for (final b in f.blocks) {
        if (b.kind == BlockKind.statements && b.windowStart >= 0) continue;
        cands.add(b);
      }
    }
    final useExact = !o.ignoreLiterals;
    final buckets = <String, List<CloneBlock>>{};
    for (final b in cands) {
      buckets
          .putIfAbsent(
            '${b.kind.index}|${useExact ? b.exactHash : b.structHash}',
            () => <CloneBlock>[],
          )
          .add(b);
    }
    final reps = <CloneBlock>[];
    for (final members in buckets.values) {
      final rep = members.first;
      // Buckets that already form a cluster are complete; smaller ones may
      // still join a near-miss family member by member.
      if (members.length < o.minOccurrencesSmall) {
        for (final m in members) {
          if (m.kind != BlockKind.expression) reps.add(m);
        }
      }
      if (members.length < 2) continue;
      final r = node(rep);
      for (var i = 1; i < members.length; i++) {
        final m = node(members[i]);
        g.addEdge(
          GraphEdge(r < m ? r : m, r < m ? m : r, 1.0, 0, 0, exact: true),
        );
      }
    }
    buckets.clear();

    // Near-miss tier on one representative per exact bucket.
    reps.sort((a, b) {
      final c = a.file.compareTo(b.file);
      return c != 0 ? c : a.offset.compareTo(b.offset);
    });
    _nearMiss(g, reps, files, abs, node);

    // Statement runs.
    final rf = RunFinder(
      files,
      o,
      floor: floor,
      postingCap: postingCap,
      maxPosting: maxPosting,
      neighbourWindow: neighbourWindow,
    );
    rf.run(g);
    lastCandidatePairs += rf.candidatePairs;
    return g;
  }

  void _nearMiss(
    SimilarityGraph g,
    List<CloneBlock> cands,
    Map<String, FileUnit> files,
    Abstraction abs,
    int Function(CloneBlock) node,
  ) {
    final o = _o;
    lastCandidatePairs = 0;
    final pool = <CloneBlock>[
      for (final b in cands)
        if (b.kind == BlockKind.function ||
            (b.kind == BlockKind.statements &&
                b.windowStart == wholeBlockWindow))
          b,
    ];
    final n = pool.length;
    if (n < 2) return;
    final kEff = math.min(k, (8 * floor).round().clamp(5, 12));
    final wEff = math.max(2, math.min(w, kEff - 3));
    final codes = <Int32List>[];
    final fps = List<List<int>?>.filled(n, null);
    final index = <int, List<int>>{};
    for (var i = 0; i < n; i++) {
      final b = pool[i];
      final c = abs.slice(files[b.file]!.tokens, b.tokStart, b.tokEnd);
      codes.add(c);
      final s = winnowCodes(c, k: kEff, w: wEff);
      if (s.isEmpty) continue;
      fps[i] = s.toList(growable: false);
      for (final f in s) {
        index.putIfAbsent(f, () => []).add(i);
      }
    }
    final counts = <int, int>{};
    for (final post in index.values) {
      if (post.length < 2 || post.length > maxPosting) continue;
      if (post.length <= postingCap) {
        for (var a = 0; a < post.length; a++) {
          for (var b = a + 1; b < post.length; b++) {
            final key = post[a] * n + post[b];
            counts[key] = (counts[key] ?? 0) + 1;
          }
        }
      } else {
        for (var a = 0; a < post.length; a++) {
          final end = a + 1 + neighbourWindow;
          for (var b = a + 1; b < end && b < post.length; b++) {
            final key = post[a] * n + post[b];
            counts[key] = (counts[key] ?? 0) + 1;
          }
        }
      }
    }
    index.clear();
    lastCandidatePairs = counts.length;
    final maxGap = o.maxGap < 40 ? 40 : o.maxGap;
    final keys = counts.keys.toList()..sort();
    for (final key in keys) {
      final shared = counts[key]!;
      final a = key ~/ n, b = key % n;
      final ba = pool[a], bb = pool[b];
      if (ba.kind != bb.kind) continue;
      if (ba.file == bb.file && ba.offset < bb.end && bb.offset < ba.end) {
        continue; // overlapping / nested in same file
      }
      final la = fps[a]!.length, lb = fps[b]!.length;
      final mn = la < lb ? la : lb;
      if (shared < 2 && mn > 3) continue;
      if (shared < 0.15 * mn) continue;
      final ca = codes[a], cb = codes[b];
      if (math.min(ca.length, cb.length) < o.minTokens) continue;
      final v = verifyPair(
        ca,
        0,
        ca.length,
        cb,
        0,
        cb.length,
        o,
        floor: floor,
        maxGap: maxGap,
      );
      if (v == null) continue;
      final u = node(ba), x = node(bb);
      g.addEdge(
        GraphEdge(
          u < x ? u : x,
          u < x ? x : u,
          v.s,
          v.edits,
          v.maxInsert,
          exact: v.s >= 0.9999 && v.edits == 0,
        ),
      );
    }
  }
}

/// Assigns rank ids (`clone-001`; explained children `clone-001.1`).
void assignRankIds(List<CloneCluster> roots) {
  void name(CloneCluster c, String id) {
    c.id = id;
    var n = 0;
    c.children.sort((a, b) => b.score.compareTo(a.score));
    for (final ch in c.children) {
      name(ch, '$id.${++n}');
    }
  }

  for (var i = 0; i < roots.length; i++) {
    name(roots[i], 'clone-${(i + 1).toString().padLeft(3, '0')}');
  }
}
