/// Plain data types for clone detection (WS-B). No dependency on other
/// workstreams; findings are emitted as `Map<String, dynamic>`.
library;

import 'dart:typed_data';

/// A 1-based source range inside a file.
class CodeRange {
  const CodeRange(this.startLine, this.startCol, this.endLine, this.endCol);

  final int startLine;
  final int startCol;
  final int endLine;
  final int endCol;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'startLine': startLine,
        'startCol': startCol,
        'endLine': endLine,
        'endCol': endCol,
      };

  @override
  String toString() => '$startLine:$startCol-$endLine:$endCol';
}

/// `windowStart` value marking a whole-block (not sliding-window) candidate.
const int wholeBlockWindow = -2;

/// What kind of code unit a block is.
enum BlockKind { function, statements, expression }

/// One candidate code block inside a file (an occurrence of a clone).
class CloneBlock {
  CloneBlock({
    required this.file,
    required this.kind,
    required this.tokStart,
    required this.tokEnd,
    required this.offset,
    required this.end,
    required this.range,
    required this.statementCount,
    required this.blockId,
    required this.windowStart,
    this.enclosingName,
    this.nameOffset = -1,
    this.nameEnd = -1,
    this.bodyOffset = -1,
  });

  /// Path relative to the scan root (forward slashes).
  final String file;
  final BlockKind kind;

  /// Half-open token range in the owning file's normalized token list.
  int tokStart;
  int tokEnd;

  /// Character offsets in the source file.
  int offset;
  int end;
  CodeRange range;
  final int statementCount;

  /// Identifies the statement list a window came from (-1 otherwise).
  final int blockId;

  /// First statement index of a window inside its block (-1 otherwise).
  final int windowStart;
  final String? enclosingName;

  /// Source span of the function name (function blocks only, else -1).
  final int nameOffset;
  final int nameEnd;

  /// Offset of the function body (function blocks only, else -1).
  final int bodyOffset;

  int get tokenCount => tokEnd - tokStart;

  // Filled by hashing.
  String exactHash = '';
  String structHash = '';
}

/// One statement list (a `Block` with at least `minStatements` statements) of
/// a file: per-statement token and source ranges. Typed data, so it crosses
/// isolate boundaries cheaply.
class StmtList {
  StmtList({
    required this.blockId,
    required this.enclosingName,
    required this.tokStart,
    required this.tokEnd,
    required this.offset,
    required this.end,
  });

  final int blockId;
  final String? enclosingName;

  /// Per statement: half-open range in the owning file's token list.
  final Int32List tokStart;
  final Int32List tokEnd;

  /// Per statement: source character range.
  final Int32List offset;
  final Int32List end;

  int get length => tokStart.length;
}

/// A parameter inferred by anti-unification.
class CloneParameter {
  const CloneParameter({
    required this.name,
    required this.type,
    required this.values,
  });

  final String name;
  final String type;

  /// The value each occurrence uses, in occurrence order.
  final List<String> values;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'type': type,
        'values': values,
      };
}

/// A proposed shared utility for a cluster.
class UtilSuggestion {
  const UtilSuggestion({
    required this.name,
    required this.signature,
    required this.body,
    required this.parameters,
    required this.extensionForm,
    this.note = '',
  });

  final String name;
  final String signature;
  final String body;
  final List<CloneParameter> parameters;

  /// Same util written as an extension member, or empty when not applicable.
  final String extensionForm;
  final String note;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'signature': signature,
        'body': body,
        'parameters': parameters.map((p) => p.toJson()).toList(),
        'extensionForm': extensionForm,
        'note': note,
      };
}

/// A group of similar blocks.
class CloneCluster {
  CloneCluster({
    required this.id,
    required this.blocks,
    required this.nearMiss,
    required this.similarity,
  });

  /// Rank id (`clone-001`), assigned after ranking.
  String id;
  final List<CloneBlock> blocks;

  /// True for Type-3 (winnowing) clusters, false for exact / structural ones.
  final bool nearMiss;
  final double similarity;
  double score = 0;
  UtilSuggestion? suggestion;

  /// Size-only score (`occurrences * avgTokens * distinctFiles`), kept for
  /// back-compat; [score] additionally folds in [interest].
  double rawScore = 0;

  /// Mean interestingness (0..1) of the members: entropy, control flow, call
  /// diversity, literal ratio.
  double interest = 1;

  /// Index in [blocks] of the medoid (the leader the cluster was grown from).
  int medoidIndex = 0;

  /// Lowest / mean verified similarity of any member to the medoid.
  double minSimilarity = 1;
  double meanSimilarity = 1;

  /// Per member (parallel to [blocks]): similarity to the medoid, and the
  /// token edits it differs by.
  List<double> memberSimilarity = const <double>[];
  List<int> memberEdits = const <int>[];

  /// Stable identifier (see `similarity/stable_ids.dart`); survives edits.
  String stableId = '';

  /// Cluster that explains this one (it is hidden from the report).
  CloneCluster? parent;

  /// Clusters this one explains (collapsed into it).
  final List<CloneCluster> children = <CloneCluster>[];

  /// True when a bigger cluster contains most members but this one has more
  /// occurrences: a better util candidate than its container.
  bool independent = false;

  /// The container of an [independent] cluster (reported alongside it).
  CloneCluster? container;

  /// "87% (~4 edits)" style summary of the weakest member.
  String get similarityLabel {
    final pct = (minSimilarity * 100).floor();
    if (!nearMiss) return '100%';
    final edits =
        memberEdits.isEmpty ? 0 : memberEdits.reduce((a, b) => a > b ? a : b);
    return '$pct% (~$edits edits)';
  }

  /// Blocks of all explained descendants, for linking in `related`.
  Iterable<CloneBlock> get childBlocks sync* {
    for (final c in children) {
      yield* c.blocks;
      yield* c.childBlocks;
    }
  }

  int get occurrences => blocks.length;
  int get distinctFiles => blocks.map((b) => b.file).toSet().length;

  /// Mean source lines per member (for rough savings estimates).
  double get avgStatementsOrLines =>
      blocks.fold<int>(
        0,
        (a, b) => a + (b.range.endLine - b.range.startLine + 1),
      ) /
      blocks.length;
  double get avgTokens =>
      blocks.fold<int>(0, (a, b) => a + b.tokenCount) / blocks.length;
}
