/// Plain, isolate-sendable complexity records used only as an internal
/// weight for ranking clone clusters. Complexity *findings* come from
/// saropa_lints (see plans/scanner/METRICS_LINTS_INTEGRATION.md).
library;

import '../models.dart';
import '../json_access.dart'; // jsonReq/jsonOpt: lint-clean JSON reads

/// Bump when the definition of a number below changes (part of any cache key).
const int kMetricsVersion = 2;

/// Cyclomatic complexity and code lines of one function-like declaration.
///
/// Closures and local functions are folded into their enclosing declaration
/// (their branches are not counted, matching saropa_lints).
class FunctionMetrics {
  const FunctionMetrics({
    required this.file,
    required this.name,
    required this.range,
    required this.cyclomatic,
    required this.loc,
    this.points = const <int>[],
  });

  factory FunctionMetrics.fromJson(Map<String, dynamic> j) => FunctionMetrics(
        file: jsonReq<String>(j, 'file'),
        name: jsonReq<String>(j, 'name'),
        range: Range.fromJson(jsonReq<Map<String, dynamic>>(j, 'range')),
        cyclomatic: jsonReq<int>(j, 'cyclomatic'),
        loc: jsonReq<int>(j, 'loc'),
        points: ((jsonOpt<List<dynamic>>(j, 'points')) ?? const <dynamic>[])
            .cast<int>(),
      );

  final String file;

  /// Qualified: `Class.method`, `Class.named` (constructor), or `function`.
  final String name;

  /// Whole declaration (without doc comment).
  final Range range;

  /// 1 + decision points (saropa_lints definition; closures excluded).
  final int cyclomatic;

  /// Code lines of the body (blank and comment-only lines excluded).
  final int loc;

  /// Flat pairs `pos, cyclomatic*100` per decision point, in source order;
  /// `pos = line << 16 | min(col, 65535)`. Lets [MetricsIndex] price a
  /// sub-range of the function.
  final List<int> points;

  Map<String, dynamic> toJson({bool withPoints = true}) => <String, dynamic>{
        'file': file,
        'name': name,
        'range': range.toJson(),
        'cyclomatic': cyclomatic,
        'loc': loc,
        if (withPoints && points.isNotEmpty) 'points': points,
      };
}

/// All function records of one file.
class FileMetrics {
  const FileMetrics({
    required this.file,
    this.functions = const <FunctionMetrics>[],
    this.parseErrors = 0,
  });

  factory FileMetrics.fromJson(Map<String, dynamic> j) => FileMetrics(
        file: jsonReq<String>(j, 'file'),
        functions:
            ((jsonOpt<List<dynamic>>(j, 'functions')) ?? const <dynamic>[])
                .map((e) => FunctionMetrics.fromJson(e as Map<String, dynamic>))
                .toList(),
        parseErrors: (jsonOpt<int>(j, 'parseErrors')) ?? 0,
      );

  final String file;

  /// In source order.
  final List<FunctionMetrics> functions;

  /// Syntax errors seen (numbers are best effort when > 0).
  final int parseErrors;

  Map<String, dynamic> toJson({bool withPoints = true}) => <String, dynamic>{
        'file': file,
        'functions':
            functions.map((f) => f.toJson(withPoints: withPoints)).toList(),
        if (parseErrors > 0) 'parseErrors': parseErrors,
      };
}
