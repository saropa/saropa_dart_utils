/// Persisted similarity graph and the pure `clustersFromGraph` function
/// (plan 03 sections 2, 5). Thresholds can be re-applied to a stored graph
/// without re-extracting or re-verifying anything.
library;

import 'dart:convert';
import 'dart:io';

import '../../json_access.dart'; // jsonReq: fail-fast typed JSON reads
// Sorted: '../../round_to' sorts directly after '../../json_access'.
import '../../round_to.dart'; // roundTo: tryParse-based rounding (replaces double.parse)
import '../clone_models.dart';
import 'options.dart';

/// One candidate block (function, whole statement list, statement run,
/// expression) in the graph.
class GraphNode {
  GraphNode(
    this.block,
    this.tokens, {
    this.interest = 1,
    this.boilerplate = false,
    this.isTest = false,
  });

  final CloneBlock block;

  /// Token count (the `n` of `S_eff(n)`).
  final int tokens;
  double interest;
  bool boilerplate;
  bool isTest;
}

/// A verified pair. `exact` edges (S = 1) come from hash buckets.
class GraphEdge {
  GraphEdge(
    this.a,
    this.b,
    this.s,
    this.edits,
    this.maxInsert, {
    this.exact = false,
  });

  final int a;
  final int b;
  final double s;

  /// Token edits (replacement counts as one).
  final int edits;

  /// Longest contiguous inserted/deleted token run.
  final int maxInsert;
  final bool exact;
}

class SimilarityGraph {
  SimilarityGraph({this.floor = 0.85, this.buildKey = '', this.digest = ''});

  /// Lowest similarity stored; thresholds below it need a rescan.
  double floor;

  /// [CloneOptions.buildKey] of the build.
  String buildKey;

  /// Content digest of the scanned files (cache validity).
  String digest;
  final List<GraphNode> nodes = <GraphNode>[];
  final List<GraphEdge> edges = <GraphEdge>[];

  int addNode(GraphNode n) {
    nodes.add(n);
    return nodes.length - 1;
  }

  void addEdge(GraphEdge e) => edges.add(e);

  bool canServe(CloneOptions o, {String? digest}) =>
      buildKey == o.buildKey &&
      o.similarity >= floor - 1e-9 &&
      (digest == null || digest == this.digest);

  // ---- persistence --------------------------------------------------------

  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': 1,
    'floor': floor,
    'buildKey': buildKey,
    'digest': digest,
    'nodes': [
      for (final n in nodes)
        <Object?>[
          n.block.file,
          n.block.kind.index,
          n.block.tokStart,
          n.block.tokEnd,
          n.block.offset,
          n.block.end,
          n.block.range.startLine,
          n.block.range.startCol,
          n.block.range.endLine,
          n.block.range.endCol,
          n.block.statementCount,
          n.block.blockId,
          n.block.windowStart,
          n.block.enclosingName,
          n.block.nameOffset,
          n.block.nameEnd,
          n.block.bodyOffset,
          n.block.exactHash,
          n.block.structHash,
          n.tokens,
          n.interest,
          n.boilerplate ? 1 : 0,
          n.isTest ? 1 : 0,
        ],
    ],
    'edges': [
      for (final e in edges)
        <Object?>[
          e.a,
          e.b,
          roundTo(e.s, 4),
          e.edits,
          e.maxInsert,
          e.exact ? 1 : 0,
        ],
    ],
  };

  static SimilarityGraph fromJson(Map<String, dynamic> j) {
    final g = SimilarityGraph(
      floor: jsonReq<num>(j, 'floor').toDouble(),
      buildKey: jsonReq<String>(j, 'buildKey'),
      digest: jsonReq<String>(j, 'digest'),
    );
    for (final raw in jsonReq<List<dynamic>>(j, 'nodes')) {
      final r = raw as List;
      final b =
          CloneBlock(
              file: r[0] as String,
              kind: BlockKind.values[r[1] as int],
              tokStart: r[2] as int,
              tokEnd: r[3] as int,
              offset: r[4] as int,
              end: r[5] as int,
              range: CodeRange(
                r[6] as int,
                r[7] as int,
                r[8] as int,
                r[9] as int,
              ),
              statementCount: r[10] as int,
              blockId: r[11] as int,
              windowStart: r[12] as int,
              enclosingName: r[13] as String?,
              nameOffset: r[14] as int,
              nameEnd: r[15] as int,
              bodyOffset: r[16] as int,
            )
            ..exactHash = r[17] as String
            ..structHash = r[18] as String;
      g.nodes.add(
        GraphNode(
          b,
          r[19] as int,
          interest: (r[20] as num).toDouble(),
          boilerplate: r[21] == 1,
          isTest: r[22] == 1,
        ),
      );
    }
    for (final raw in jsonReq<List<dynamic>>(j, 'edges')) {
      final r = raw as List;
      g.edges.add(
        GraphEdge(
          r[0] as int,
          r[1] as int,
          (r[2] as num).toDouble(),
          r[3] as int,
          r[4] as int,
          exact: r[5] == 1,
        ),
      );
    }
    return g;
  }

  void save(String path) {
    final f = File(path);
    f.parent.createSync(recursive: true);
    final tmp = File('$path.tmp');
    tmp.writeAsStringSync(jsonEncode(toJson()));
    tmp.renameSync(path);
  }

  static SimilarityGraph? load(String path) {
    try {
      final f = File(path);
      if (!f.existsSync()) return null;
      return fromJson(jsonDecode(f.readAsStringSync()) as Map<String, dynamic>);
    } on Object {
      return null;
    }
  }

  /// Histogram of non-exact edge similarities (bins of 0.05 from 0.5).
  Map<String, int> histogram() {
    final h = <String, int>{};
    for (final e in edges) {
      if (e.exact) continue;
      final b = ((e.s * 20).floor() / 20).toStringAsFixed(2);
      h[b] = (h[b] ?? 0) + 1;
    }
    final keys = h.keys.toList()..sort();
    return {for (final k in keys) k: h[k]!};
  }
}

bool _passes(SimilarityGraph g, GraphEdge e, CloneOptions o) {
  final na = g.nodes[e.a], nb = g.nodes[e.b];
  if (!o.includeTests && (na.isTest || nb.isTest)) return false;
  if (o.excludeBoilerplate && (na.boilerplate || nb.boilerplate)) return false;
  if (o.crossFileOnly && na.block.file == nb.block.file) return false;
  if (na.block.kind == BlockKind.statements &&
      na.block.statementCount < o.minStatements) {
    return false;
  }
  if (nb.block.kind == BlockKind.statements &&
      nb.block.statementCount < o.minStatements) {
    return false;
  }
  if (e.exact) return true;
  final n = na.tokens < nb.tokens ? na.tokens : nb.tokens;
  if (n < o.minTokens) return false;
  if (e.maxInsert > o.maxGap) return false;
  return e.s >= o.effectiveSimilarity(n);
}

bool _overlap(CloneBlock a, CloneBlock b) =>
    a.file == b.file && a.offset < b.end && b.offset < a.end;

/// Non-overlapping subset, deterministic (file, offset order).
List<int> _dedupe(List<int> ids, SimilarityGraph g) {
  final sorted = [...ids]
    ..sort((x, y) {
      final a = g.nodes[x].block, b = g.nodes[y].block;
      final c = a.file.compareTo(b.file);
      return c != 0 ? c : a.offset.compareTo(b.offset);
    });
  final out = <int>[];
  for (final id in sorted) {
    final b = g.nodes[id].block;
    if (out.isNotEmpty) {
      final last = g.nodes[out.last].block;
      if (last.file == b.file && b.offset < last.end) continue;
    }
    out.add(id);
  }
  return out;
}

/// Leader / medoid clustering of the edges that pass [o] (no single-linkage
/// chaining: every member is directly similar to the leader). Pure.
List<CloneCluster> clustersFromGraph(
  SimilarityGraph g,
  CloneOptions o, {
  int maxClusterSize = 60,
}) {
  final adj = List<List<(int, GraphEdge)>>.generate(
    g.nodes.length,
    (_) => <(int, GraphEdge)>[],
  );
  for (final e in g.edges) {
    if (!_passes(g, e, o)) continue;
    adj[e.a].add((e.b, e));
    adj[e.b].add((e.a, e));
  }
  final order =
      <int>[
        for (var i = 0; i < adj.length; i++)
          if (adj[i].isNotEmpty) i,
      ]..sort((x, y) {
        final d = adj[y].length.compareTo(adj[x].length);
        if (d != 0) return d;
        final t = g.nodes[y].tokens.compareTo(g.nodes[x].tokens);
        return t != 0 ? t : x.compareTo(y);
      });
  final assigned = List<bool>.filled(g.nodes.length, false);
  final out = <CloneCluster>[];
  for (final leader in order) {
    if (assigned[leader]) continue;
    final cand =
        <(int, GraphEdge)>[
          for (final p in adj[leader])
            if (!assigned[p.$1]) p,
        ]..sort((x, y) {
          final d = y.$2.s.compareTo(x.$2.s);
          return d != 0 ? d : x.$1.compareTo(y.$1);
        });
    // Exact (hash-bucket) members are unbounded; fuzzy ones are capped so a
    // cluster's diameter stays bounded.
    final take = <(int, GraphEdge)>[];
    for (final p in cand) {
      if (!p.$2.exact && take.length >= maxClusterSize - 1) continue;
      take.add(p);
    }
    final sim = <int, GraphEdge>{for (final p in take) p.$1: p.$2};
    final ids = _dedupe(<int>[leader, ...take.map((p) => p.$1)], g);
    if (!ids.contains(leader)) {
      // The leader overlapped a better-placed member; keep it as medoid.
      ids
        ..removeWhere((i) => _overlap(g.nodes[i].block, g.nodes[leader].block))
        ..add(leader);
    }
    final lb = g.nodes[leader].block;
    if (ids.length < o.requiredOccurrences(lb.statementCount, lb.tokenCount))
      continue;
    for (final i in ids) {
      assigned[i] = true;
    }
    ids.sort((x, y) {
      final a = g.nodes[x].block, b = g.nodes[y].block;
      final c = a.file.compareTo(b.file);
      return c != 0 ? c : a.offset.compareTo(b.offset);
    });
    var minS = 1.0, sum = 0.0, exactAll = true;
    final msim = <double>[], medits = <int>[];
    for (final i in ids) {
      if (i == leader) {
        msim.add(1.0);
        medits.add(0);
        sum += 1.0;
        continue;
      }
      final e = sim[i]!;
      msim.add(e.s);
      medits.add(e.edits);
      sum += e.s;
      if (e.s < minS) minS = e.s;
      if (!e.exact) exactAll = false;
    }
    final c =
        CloneCluster(
            id: '',
            blocks: [for (final i in ids) g.nodes[i].block],
            nearMiss: !exactAll,
            similarity: ids.length == 1 ? 1.0 : minS,
          )
          ..medoidIndex = ids.indexOf(leader)
          ..minSimilarity = minS
          ..meanSimilarity = sum / ids.length
          ..memberSimilarity = msim
          ..memberEdits = medits
          ..interest =
              ids.fold<double>(0, (a, i) => a + g.nodes[i].interest) /
              ids.length;
    out.add(c);
  }
  return out;
}

/// One row of a threshold sweep.
class SweepRow {
  SweepRow(
    this.similarity,
    this.clusters,
    this.blocks,
    this.roots,
    this.linesSaved,
  );
  final double similarity;
  final int clusters;
  final int blocks;
  final int roots;
  final int linesSaved;
}

/// Cluster counts for each similarity in `[from, to]` (inclusive, step).
/// [reduce] post-processes clusters (e.g. subsumption) and returns roots.
List<SweepRow> sweepGraph(
  SimilarityGraph g,
  CloneOptions o, {
  required double from,
  required double to,
  double step = 0.05,
  List<CloneCluster> Function(List<CloneCluster>)? reduce,
}) {
  final rows = <SweepRow>[];
  for (var s = from; s <= to + 1e-9; s += step) {
    final sv = roundTo(s, 4);
    final cl = clustersFromGraph(g, o.copyWith(similarity: sv));
    final roots = reduce == null ? cl : reduce(cl);
    var blocks = 0, saved = 0;
    for (final c in roots) {
      blocks += c.occurrences;
      saved += ((c.occurrences - 1) * c.avgStatementsOrLines).round();
    }
    rows.add(SweepRow(sv, cl.length, blocks, roots.length, saved));
  }
  return rows;
}

/// Plain-text table of [rows] ("0.80 -> 41 clusters, ...").
String formatSweep(List<SweepRow> rows) {
  final sb = StringBuffer(
    'similarity  clusters  reported  blocks  ~lines saved\n',
  );
  for (final r in rows) {
    sb.writeln(
      '${r.similarity.toStringAsFixed(2).padLeft(10)}  '
      '${'${r.clusters}'.padLeft(8)}  ${'${r.roots}'.padLeft(8)}  '
      '${'${r.blocks}'.padLeft(6)}  ${'${r.linesSaved}'.padLeft(12)}',
    );
  }
  return sb.toString();
}
