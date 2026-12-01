/// Clusters candidate blocks into clones using hash buckets and an inverted
/// winnowing index (no all-pairs comparison).
library;

import 'block_extractor.dart';
import 'clone_models.dart';
import 'hashing.dart';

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
  });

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

  /// Candidate pair count of the last near-miss pass (for benchmarks).
  int lastCandidatePairs = 0;

  List<CloneCluster> detect(Map<String, FileUnit> files) {
    final all = <CloneBlock>[];
    for (final f in files.values) {
      all.addAll(f.blocks);
    }

    final clustered = <CloneBlock>{};
    final clusters = <CloneCluster>[];

    // Stage 1: exact / structural buckets.
    final buckets = <String, List<CloneBlock>>{};
    for (final b in all) {
      buckets.putIfAbsent('${b.kind.index}|${b.structHash}', () => []).add(b);
    }
    for (final members in buckets.values) {
      if (members.length < minOccurrences) continue;
      final m = _dedupeOverlaps(members);
      if (m.length < minOccurrences) continue;
      clusters.add(
          CloneCluster(id: '', blocks: m, nearMiss: false, similarity: 1.0));
      clustered.addAll(m);
    }
    buckets.clear();

    _mergeWindowRuns(clusters, files);

    // Stage 2: near-miss via winnowing + inverted index.
    clusters.addAll(_nearMiss(
        all.where((b) {
          return (b.kind == BlockKind.function ||
                  (b.kind == BlockKind.statements &&
                      b.windowStart == wholeBlockWindow)) &&
              !clustered.contains(b);
        }).toList(),
        files));

    // Subsumption, ranking.
    final kept = _subsume(clusters.where((c) => !_isBoilerplate(c)).toList());
    for (final c in kept) {
      c.score = c.occurrences * c.avgTokens * c.distinctFiles;
    }
    kept.sort((a, b) {
      final d = b.score.compareTo(a.score);
      if (d != 0) return d;
      return a.blocks.first.file.compareTo(b.blocks.first.file);
    });
    final out = <CloneCluster>[];
    for (var i = 0; i < kept.length; i++) {
      final c = kept[i];
      out.add(CloneCluster(
          id: 'clone-${(i + 1).toString().padLeft(3, '0')}',
          blocks: c.blocks,
          nearMiss: c.nearMiss,
          similarity: c.similarity)
        ..score = c.score);
    }
    return out;
  }

  bool _isBoilerplate(CloneCluster c) =>
      c.occurrences >= boilerplateOccurrences &&
      c.avgTokens < boilerplateMaxTokens;

  List<CloneBlock> _dedupeOverlaps(List<CloneBlock> members) {
    final sorted = [...members]..sort((a, b) {
        final c = a.file.compareTo(b.file);
        return c != 0 ? c : a.offset.compareTo(b.offset);
      });
    final out = <CloneBlock>[];
    for (final b in sorted) {
      if (out.isNotEmpty &&
          out.last.file == b.file &&
          b.offset < out.last.end) {
        continue;
      }
      out.add(b);
    }
    return out;
  }

  // ---- window run merging -------------------------------------------------

  String _key(CloneBlock b, int shift) =>
      '${b.file}:${b.blockId}:${b.windowStart + shift}';

  String _setKey(Iterable<String> keys) => (keys.toList()..sort()).join('|');

  void _mergeWindowRuns(
      List<CloneCluster> clusters, Map<String, FileUnit> files) {
    final winIdx = <int>[
      for (var i = 0; i < clusters.length; i++)
        if (clusters[i].blocks.first.kind == BlockKind.statements &&
            clusters[i].blocks.first.windowStart >= 0)
          i
    ];
    if (winIdx.length < 2) return;
    final bySet = <String, int>{};
    for (final i in winIdx) {
      bySet[_setKey(clusters[i].blocks.map((b) => _key(b, 0)))] = i;
    }
    final parent = <int, int>{for (final i in winIdx) i: i};
    int find(int x) {
      while (parent[x] != x) {
        parent[x] = parent[parent[x]!]!;
        x = parent[x]!;
      }
      return x;
    }

    for (final i in winIdx) {
      final shifted = _setKey(clusters[i].blocks.map((b) => _key(b, 1)));
      final j = bySet[shifted];
      if (j != null && j != i) parent[find(i)] = find(j);
    }
    final groups = <int, List<int>>{};
    for (final i in winIdx) {
      groups.putIfAbsent(find(i), () => []).add(i);
    }
    final remove = <int>{};
    final added = <CloneCluster>[];
    for (final g in groups.values) {
      if (g.length < 2) continue;
      // blocks grouped per (file, blockId) -> windows
      final per = <String, List<CloneBlock>>{};
      for (final i in g) {
        for (final b in clusters[i].blocks) {
          per.putIfAbsent('${b.file}:${b.blockId}', () => []).add(b);
        }
        remove.add(i);
      }
      final merged = <CloneBlock>[];
      for (final ws in per.values) {
        ws.sort((a, b) => a.windowStart.compareTo(b.windowStart));
        var runFirst = ws.first;
        var runLast = ws.first;
        void flush() {
          final f = files[runFirst.file]!;
          final nb = CloneBlock(
            file: runFirst.file,
            kind: BlockKind.statements,
            tokStart: runFirst.tokStart,
            tokEnd: runLast.tokEnd,
            offset: runFirst.offset,
            end: runLast.end,
            range: f.rangeOf(runFirst.offset, runLast.end),
            statementCount: runLast.windowStart -
                runFirst.windowStart +
                runFirst.statementCount,
            blockId: runFirst.blockId,
            windowStart: runFirst.windowStart,
            enclosingName: runFirst.enclosingName,
          );
          final h = hashSlice(f.tokens, nb.tokStart, nb.tokEnd);
          nb.exactHash = h.exact;
          nb.structHash = h.struct;
          merged.add(nb);
        }

        for (final b in ws.skip(1)) {
          if (b.windowStart <= runLast.windowStart + 1) {
            if (b.windowStart > runLast.windowStart) runLast = b;
          } else {
            flush();
            runFirst = b;
            runLast = b;
          }
        }
        flush();
      }
      final m = _dedupeOverlaps(merged);
      if (m.length >= minOccurrences) {
        added.add(
            CloneCluster(id: '', blocks: m, nearMiss: false, similarity: 1.0));
      }
    }
    if (remove.isEmpty) return;
    final keep = <CloneCluster>[
      for (var i = 0; i < clusters.length; i++)
        if (!remove.contains(i)) clusters[i],
      ...added,
    ];
    clusters
      ..clear()
      ..addAll(keep);
  }

  // ---- near-miss ----------------------------------------------------------

  List<CloneCluster> _nearMiss(
      List<CloneBlock> cands, Map<String, FileUnit> files) {
    final n = cands.length;
    if (n < minOccurrences) return const [];
    final fps = List<List<int>?>.filled(n, null);
    final index = <int, List<int>>{};
    for (var i = 0; i < n; i++) {
      final b = cands[i];
      final toks = sliceTokens(files[b.file]!.tokens, b.tokStart, b.tokEnd,
          struct: true);
      final s = winnow(toks, k: k, w: w);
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
        // Large clone families: compare each block only with its next few
        // neighbours in the (ascending) posting list. Members of one family
        // appear in the same order across their shared fingerprints, so the
        // adjacent pairs repeat and accumulate, keeping the work linear.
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

    // Complete-linkage agglomeration. Edges are visited from most to least
    // similar; two groups merge only when EVERY cross pair is verified (by
    // the real fingerprint Jaccard) to meet the threshold, so similarity
    // cannot chain transitively (A~B, B~C but A!~C). Group size is capped.
    final fpSets = List<Set<int>?>.filled(n, null);
    Set<int> setOf(int i) => fpSets[i] ??= fps[i]!.toSet();
    double jaccard(int a, int b) {
      final sa = setOf(a), sb = setOf(b);
      final small = sa.length <= sb.length ? sa : sb;
      final big = identical(small, sa) ? sb : sa;
      var shared = 0;
      for (final f in small) {
        if (big.contains(f)) shared++;
      }
      return shared / (sa.length + sb.length - shared);
    }

    final edges = <(int, int, double)>[];
    counts.forEach((key, shared) {
      final a = key ~/ n;
      final b = key % n;
      final ba = cands[a], bb = cands[b];
      if (ba.file == bb.file && ba.offset < bb.end && bb.offset < ba.end) {
        return; // overlapping / nested in same file
      }
      final la = fps[a]!.length, lb = fps[b]!.length;
      final sim = shared / (la + lb - shared);
      if (sim >= similarity) edges.add((a, b, sim));
    });
    edges.sort((x, y) {
      final d = y.$3.compareTo(x.$3);
      if (d != 0) return d;
      final e = x.$1.compareTo(y.$1);
      return e != 0 ? e : x.$2.compareTo(y.$2);
    });

    final parent = List<int>.generate(n, (i) => i);
    int find(int x) {
      while (parent[x] != x) {
        parent[x] = parent[parent[x]];
        x = parent[x];
      }
      return x;
    }

    final members = <int, List<int>>{};
    final minSimOf = <int, double>{};
    for (final e in edges) {
      final ra = find(e.$1), rb = find(e.$2);
      if (ra == rb) continue;
      final ma = members[ra] ?? [ra];
      final mb = members[rb] ?? [rb];
      if (ma.length + mb.length > maxClusterSize) continue;
      var minSim = e.$3;
      var ok = true;
      for (final x in ma) {
        for (final y in mb) {
          if ((x == e.$1 && y == e.$2) || (x == e.$2 && y == e.$1)) continue;
          final j = jaccard(x, y);
          if (j < similarity) {
            ok = false;
            break;
          }
          if (j < minSim) minSim = j;
        }
        if (!ok) break;
      }
      if (!ok) continue;
      parent[ra] = rb;
      members[rb] = [...ma, ...mb];
      members.remove(ra);
      final prev = [minSimOf.remove(ra), minSimOf[rb]].whereType<double>();
      minSimOf[rb] = prev.fold<double>(minSim, (m, v) => v < m ? v : m);
    }
    final out = <CloneCluster>[];
    members.forEach((root, ids) {
      if (ids.length < minOccurrences) return;
      final m = _dedupeOverlaps([for (final i in ids) cands[i]]);
      if (m.length < minOccurrences) return;
      out.add(CloneCluster(
          id: '',
          blocks: m,
          nearMiss: true,
          similarity: minSimOf[root] ?? similarity));
    });
    return out;
  }

  // ---- subsumption --------------------------------------------------------

  List<CloneCluster> _subsume(List<CloneCluster> clusters) {
    final order = [...clusters]..sort((a, b) =>
        (b.avgTokens * 1000 + b.occurrences)
            .compareTo(a.avgTokens * 1000 + a.occurrences));
    final keptByFile = <String, List<CloneBlock>>{};
    final kept = <CloneCluster>[];
    bool contained(CloneBlock b) {
      final list = keptByFile[b.file];
      if (list == null) return false;
      for (final o in list) {
        if (o.offset <= b.offset && b.end <= o.end) return true;
      }
      return false;
    }

    for (final c in order) {
      if (c.blocks.every(contained)) continue;
      kept.add(c);
      for (final b in c.blocks) {
        keptByFile.putIfAbsent(b.file, () => []).add(b);
      }
    }
    return kept;
  }
}
