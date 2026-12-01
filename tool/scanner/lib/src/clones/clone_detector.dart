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
  });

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
    final kept = _subsume(clusters);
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

    final parent = List<int>.generate(n, (i) => i);
    int find(int x) {
      while (parent[x] != x) {
        parent[x] = parent[parent[x]];
        x = parent[x];
      }
      return x;
    }

    final edgeSim = <int, double>{};
    counts.forEach((key, shared) {
      final a = key ~/ n;
      final b = key % n;
      final ba = cands[a], bb = cands[b];
      if (ba.file == bb.file && ba.offset < bb.end && bb.offset < ba.end) {
        return; // overlapping / nested in same file
      }
      final la = fps[a]!.length, lb = fps[b]!.length;
      final sim = shared / (la + lb - shared);
      if (sim >= similarity) {
        parent[find(a)] = find(b);
        edgeSim[key] = sim;
      }
    });
    final groups = <int, List<int>>{};
    for (var i = 0; i < n; i++) {
      if (fps[i] == null) continue;
      groups.putIfAbsent(find(i), () => []).add(i);
    }
    final minSimOf = <int, double>{};
    edgeSim.forEach((key, sim) {
      final r = find(key ~/ n);
      final cur = minSimOf[r];
      if (cur == null || sim < cur) minSimOf[r] = sim;
    });
    final out = <CloneCluster>[];
    groups.forEach((root, ids) {
      if (ids.length < minOccurrences) return;
      final m = _dedupeOverlaps([for (final i in ids) cands[i]]);
      if (m.length < minOccurrences) return;
      // A bucket of structurally identical blocks is not "near" miss.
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
