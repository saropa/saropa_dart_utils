/// Plain data types for clone detection (WS-B). No dependency on other
/// workstreams; findings are emitted as `Map<String, dynamic>`.
library;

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

  Map<String, dynamic> toJson() =>
      <String, dynamic>{'name': name, 'type': type, 'values': values};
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

  final String id;
  final List<CloneBlock> blocks;

  /// True for Type-3 (winnowing) clusters, false for exact / structural ones.
  final bool nearMiss;
  final double similarity;
  double score = 0;
  UtilSuggestion? suggestion;

  int get occurrences => blocks.length;
  int get distinctFiles => blocks.map((b) => b.file).toSet().length;
  double get avgTokens =>
      blocks.fold<int>(0, (a, b) => a + b.tokenCount) / blocks.length;
}
