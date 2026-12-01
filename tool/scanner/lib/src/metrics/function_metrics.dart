/// Plain, isolate-sendable metric records (no AST references).
library;

import 'dart:math' as math;

import '../models.dart';

/// Halstead-lite counts from tokens of one declaration.
class Halstead {
  const Halstead({
    required this.distinctOperators,
    required this.distinctOperands,
    required this.totalOperators,
    required this.totalOperands,
  });

  factory Halstead.fromJson(Map<String, dynamic> j) => Halstead(
        distinctOperators: j['n1'] as int,
        distinctOperands: j['n2'] as int,
        totalOperators: j['N1'] as int,
        totalOperands: j['N2'] as int,
      );

  final int distinctOperators; // n1
  final int distinctOperands; // n2
  final int totalOperators; // N1
  final int totalOperands; // N2

  int get vocabulary => distinctOperators + distinctOperands;
  int get length => totalOperators + totalOperands;

  /// `length * log2(vocabulary)`; 0 for an empty vocabulary.
  double get volume => vocabulary < 2 ? 0 : length * _log2(vocabulary);

  /// `(n1 / 2) * (N2 / n2)`; 0 when there are no operands.
  double get difficulty => distinctOperands == 0
      ? 0
      : (distinctOperators / 2) * (totalOperands / distinctOperands);

  double get effort => volume * difficulty;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'n1': distinctOperators,
        'n2': distinctOperands,
        'N1': totalOperators,
        'N2': totalOperands,
      };

  static double _log2(num x) => math.log(x) / math.ln2;
}

/// Metrics of one function, method, constructor, getter, setter or operator.
///
/// Closures and local functions are folded into their enclosing declaration.
class FunctionMetrics {
  const FunctionMetrics({
    required this.file,
    required this.name,
    required this.kind,
    required this.range,
    required this.nameRange,
    required this.cyclomatic,
    required this.cognitive,
    required this.maxNesting,
    required this.loc,
    required this.statements,
    required this.params,
    required this.requiredParams,
    required this.returns,
    this.className,
    this.isBuild = false,
    this.halstead,
    this.points = const <int>[],
  });

  factory FunctionMetrics.fromJson(Map<String, dynamic> j) => FunctionMetrics(
        file: j['file'] as String,
        name: j['name'] as String,
        kind: j['kind'] as String,
        className: j['className'] as String?,
        range: Range.fromJson(j['range'] as Map<String, dynamic>),
        nameRange: Range.fromJson(j['nameRange'] as Map<String, dynamic>),
        cyclomatic: j['cyclomatic'] as int,
        cognitive: j['cognitive'] as int,
        maxNesting: j['maxNesting'] as int,
        loc: j['loc'] as int,
        statements: j['statements'] as int,
        params: j['params'] as int,
        requiredParams: j['requiredParams'] as int,
        returns: j['returns'] as int,
        isBuild: (j['isBuild'] as bool?) ?? false,
        halstead: j['halstead'] == null
            ? null
            : Halstead.fromJson(j['halstead'] as Map<String, dynamic>),
        points: ((j['points'] as List<dynamic>?) ?? const <dynamic>[])
            .cast<int>(),
      );

  final String file;

  /// Qualified: `Class.method`, `Class.named` (constructor), or `function`.
  final String name;

  /// `function`, `method`, `constructor`, `getter`, `setter` or `operator`.
  final String kind;
  final String? className;

  /// Whole declaration (without doc comment).
  final Range range;

  /// Name token only; where findings are reported.
  final Range nameRange;

  /// 1 + decision points (saropa_lints definition; closures excluded).
  final int cyclomatic;

  /// Sonar-style cognitive complexity (closures included, nested).
  final int cognitive;

  /// Max Block nesting inside the body (saropa_lints `avoid_deep_nesting`).
  final int maxNesting;

  /// Code lines of the body (blank and comment-only lines excluded).
  final int loc;

  /// Statements in the body, closures included, blocks excluded.
  final int statements;
  final int params;

  /// Required positional + required named parameters.
  final int requiredParams;

  /// `return` statements of the function itself (closures excluded).
  final int returns;

  /// Looks like a Flutter `build` method (size is reported as `buildSize`).
  final bool isBuild;

  /// Present only when Halstead collection was enabled.
  final Halstead? halstead;

  /// Flat triples `pos, cyclomatic*100, cognitive` per decision point, in
  /// source order; `pos = line << 16 | min(col, 65535)`. Used by
  /// [MetricsIndex] to price sub-ranges of the function. Not in reports.
  final List<int> points;

  Map<String, dynamic> toJson({bool withPoints = true}) => <String, dynamic>{
        'file': file,
        'name': name,
        'kind': kind,
        if (className != null) 'className': className,
        'range': range.toJson(),
        'nameRange': nameRange.toJson(),
        'cyclomatic': cyclomatic,
        'cognitive': cognitive,
        'maxNesting': maxNesting,
        'loc': loc,
        'statements': statements,
        'params': params,
        'requiredParams': requiredParams,
        'returns': returns,
        if (isBuild) 'isBuild': true,
        if (halstead != null) 'halstead': halstead!.toJson(),
        if (withPoints && points.isNotEmpty) 'points': points,
      };
}

/// Member counts of one class-like declaration (god-class input).
class ClassMetrics {
  const ClassMetrics({
    required this.file,
    required this.name,
    required this.kind,
    required this.range,
    required this.nameRange,
    required this.fields,
    required this.methods,
    required this.members,
    required this.lines,
  });

  factory ClassMetrics.fromJson(Map<String, dynamic> j) => ClassMetrics(
        file: j['file'] as String,
        name: j['name'] as String,
        kind: j['kind'] as String,
        range: Range.fromJson(j['range'] as Map<String, dynamic>),
        nameRange: Range.fromJson(j['nameRange'] as Map<String, dynamic>),
        fields: j['fields'] as int,
        methods: j['methods'] as int,
        members: j['members'] as int,
        lines: j['lines'] as int,
      );

  final String file;
  final String name;

  /// `class`, `mixin`, `enum`, `extension` or `extensionType`.
  final String kind;
  final Range range;
  final Range nameRange;

  /// Variables of non-(static const/final) fields (saropa_lints counting).
  final int fields;

  /// Methods that are not getters or setters (constructors excluded).
  final int methods;

  /// Every member declaration.
  final int members;

  /// Line span of the declaration (blank and comment lines included).
  final int lines;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'file': file,
        'name': name,
        'kind': kind,
        'range': range.toJson(),
        'nameRange': nameRange.toJson(),
        'fields': fields,
        'methods': methods,
        'members': members,
        'lines': lines,
      };
}

/// All metrics of one file.
class FileMetrics {
  const FileMetrics({
    required this.file,
    this.functions = const <FunctionMetrics>[],
    this.classes = const <ClassMetrics>[],
    this.parseErrors = 0,
  });

  factory FileMetrics.fromJson(Map<String, dynamic> j) => FileMetrics(
        file: j['file'] as String,
        functions: ((j['functions'] as List<dynamic>?) ?? const <dynamic>[])
            .map((e) => FunctionMetrics.fromJson(e as Map<String, dynamic>))
            .toList(),
        classes: ((j['classes'] as List<dynamic>?) ?? const <dynamic>[])
            .map((e) => ClassMetrics.fromJson(e as Map<String, dynamic>))
            .toList(),
        parseErrors: (j['parseErrors'] as int?) ?? 0,
      );

  final String file;

  /// In source order.
  final List<FunctionMetrics> functions;
  final List<ClassMetrics> classes;

  /// Syntax errors seen (metrics are best effort when > 0).
  final int parseErrors;

  Map<String, dynamic> toJson({bool withPoints = true}) => <String, dynamic>{
        'file': file,
        'functions':
            functions.map((f) => f.toJson(withPoints: withPoints)).toList(),
        'classes': classes.map((c) => c.toJson()).toList(),
        if (parseErrors > 0) 'parseErrors': parseErrors,
      };
}
