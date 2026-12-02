/// Counters describing what the noise filters removed (`--why-filtered`).
library;

/// Why a file or cluster was dropped.
abstract final class NoiseReason {
  // File level (nothing in the file takes part in clustering).
  static const String generatedPath = 'generated-path';
  static const String generatedHeader = 'generated-header';
  static const String lowPriorityPath = 'low-priority-path';
  static const String dataTableFile = 'data-table-file';

  // Cluster level (dropped before parent/child subsumption).
  static const String dataTable = 'data-table';
  static const String declarative = 'declarative-shape';
  static const String shortExpression = 'short-expression';
  static const String hugeTiny = 'huge-tiny-cluster';
  static const String singleFileSmall = 'single-file-small';

  static const List<String> fileReasons = <String>[
    generatedPath,
    generatedHeader,
    lowPriorityPath,
    dataTableFile,
  ];
  static const List<String> clusterReasons = <String>[
    dataTable,
    declarative,
    shortExpression,
    hugeTiny,
    singleFileSmall,
  ];
}

/// Per-reason counts plus a few example locations each.
class NoiseStats {
  /// Files dropped, by reason.
  final Map<String, int> files = <String, int>{};

  /// Clusters dropped (before subsumption), by reason.
  final Map<String, int> clusters = <String, int>{};

  /// Blocks (cluster members) dropped, by reason.
  final Map<String, int> blocks = <String, int>{};

  /// Up to [maxExamples] `path[:line]` examples per reason.
  final Map<String, List<String>> examples = <String, List<String>>{};
  static const int maxExamples = 5;

  /// Files that entered the filter / survived it.
  int filesSeen = 0;
  int filesKept = 0;

  /// Raw clusters that entered the cluster filters / survived them.
  int clustersSeen = 0;
  int clustersKept = 0;

  void file(String reason, String path) {
    files[reason] = (files[reason] ?? 0) + 1;
    _example(reason, path);
  }

  void cluster(String reason, int members, String where) {
    clusters[reason] = (clusters[reason] ?? 0) + 1;
    blocks[reason] = (blocks[reason] ?? 0) + members;
    _example(reason, where);
  }

  void _example(String reason, String where) {
    final l = examples.putIfAbsent(reason, () => <String>[]);
    if (l.length < maxExamples) l.add(where);
  }

  int get filesDropped => files.values.fold(0, (a, b) => a + b);
  int get clustersDropped => clusters.values.fold(0, (a, b) => a + b);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'filesSeen': filesSeen,
        'filesKept': filesKept,
        'filesDropped': files,
        'clustersSeen': clustersSeen,
        'clustersKept': clustersKept,
        'clustersDropped': clusters,
        'blocksDropped': blocks,
        'examples': examples,
      };

  /// Multi-line human summary for `--why-filtered`.
  String describe() {
    final sb = StringBuffer()
      ..writeln(
        'noise filters: $filesDropped of $filesSeen files dropped, '
        '$clustersDropped of $clustersSeen candidate clusters dropped',
      );
    for (final r in NoiseReason.fileReasons) {
      final n = files[r];
      if (n == null) continue;
      sb.writeln('  file    $r: $n  (e.g. ${examples[r]!.take(2).join(', ')})');
    }
    for (final r in NoiseReason.clusterReasons) {
      final n = clusters[r];
      if (n == null) continue;
      sb.writeln(
        '  cluster $r: $n (${blocks[r]} members)  '
        '(e.g. ${examples[r]!.take(2).join(', ')})',
      );
    }
    return sb.toString().trimRight();
  }
}
