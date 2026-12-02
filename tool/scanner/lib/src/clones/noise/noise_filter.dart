/// Noise filters for clone detection: generated code, data tables, test and
/// example material, declaration-only shapes, tiny expression clusters,
/// boilerplate-sized mega clusters and local single-file idioms.
///
/// File-level filters run before the similarity graph is built; cluster-level
/// filters run on raw clusters BEFORE parent/child subsumption so a noisy
/// parent never hides a genuine inner cluster.
library;

import '../block_extractor.dart';
import '../clone_models.dart';
import '../similarity/options.dart';
import 'generated.dart';
import 'noise_stats.dart';
import 'path_filters.dart';
import 'shape.dart';

class NoiseFilter {
  NoiseFilter(this.options, [NoiseStats? stats])
      : stats = stats ?? NoiseStats();

  final CloneOptions options;
  final NoiseStats stats;

  bool get _on => options.noiseFilters;

  /// Why [u] must not take part in clustering, or null.
  String? fileVerdict(FileUnit u) {
    if (!_on) return null;
    if (options.excludeGenerated) {
      if (isGeneratedPath(u.path)) return NoiseReason.generatedPath;
      if (hasGeneratedHeader(u.source)) return NoiseReason.generatedHeader;
    }
    if (options.excludeLowPriority && isLowPriorityPath(u.path)) {
      return NoiseReason.lowPriorityPath;
    }
    if (options.excludeDataTables && u.tokens.length >= 40) {
      final s = Shape.of(u.tokens, 0, u.tokens.length);
      if (s.words >= 40 && s.literalRatio >= options.dataLiteralRatio) {
        return NoiseReason.dataTableFile;
      }
    }
    return null;
  }

  /// [files] without the dropped files; counts into [stats].
  Map<String, FileUnit> filterFiles(Map<String, FileUnit> files) {
    stats.filesSeen = files.length;
    if (!_on) {
      stats.filesKept = files.length;
      return files;
    }
    final kept = <String, FileUnit>{};
    for (final e in files.entries) {
      final r = fileVerdict(e.value);
      if (r == null) {
        kept[e.key] = e.value;
      } else {
        stats.file(r, e.key);
      }
    }
    stats.filesKept = kept.length;
    return kept;
  }

  /// Why one block is noise (data table / declaration-only), or null.
  String? blockVerdict(FileUnit u, CloneBlock b) {
    final o = options;
    final s = Shape.of(u.tokens, b.tokStart, b.tokEnd);
    if (s.words == 0) return null;
    if (o.excludeDataTables &&
        s.words >= 8 &&
        s.literalRatio >= o.dataLiteralRatio) {
      return NoiseReason.dataTable;
    }
    if (o.excludeDeclarative &&
        b.statementCount < o.declarativeMinStatements &&
        s.declarativeRatio >= o.declarativeRatio &&
        s.control <= 2) {
      return NoiseReason.declarative;
    }
    return null;
  }

  /// Why [c] is noise, or null. Counts into [stats] when dropped.
  String? clusterVerdict(CloneCluster c, Map<String, FileUnit> files) {
    if (!_on) return null;
    final o = options;
    final n = c.blocks.length;
    final first = c.blocks.first;
    final where = '${first.file}:${first.range.startLine}';
    String? reason;
    if (n >= o.hugeClusterMembers && c.avgTokens < o.hugeClusterMaxTokens) {
      reason = NoiseReason.hugeTiny;
    } else if (c.blocks.every((b) => b.kind == BlockKind.expression) &&
        c.avgTokens < o.minExpressionTokens) {
      reason = NoiseReason.shortExpression;
    } else if (o.singleFileMinTokens > 0 &&
        c.distinctFiles == 1 &&
        c.avgTokens < o.singleFileMinTokens) {
      reason = NoiseReason.singleFileSmall;
    } else {
      final votes = <String, int>{};
      for (final b in c.blocks) {
        final u = files[b.file];
        if (u == null) continue;
        final r = blockVerdict(u, b);
        if (r != null) votes[r] = (votes[r] ?? 0) + 1;
      }
      var best = 0;
      votes.forEach((r, v) {
        if (v > best) {
          best = v;
          reason = r;
        }
      });
      if (best * 2 < n) reason = null;
    }
    if (reason != null) stats.cluster(reason!, n, where);
    return reason;
  }
}
