/// Pure lookup of metrics by file and source range.
///
/// The clone detector asks "how complex is this duplicated block" to rank
/// clones by complexity-weighted ROI (`score * mean(weight)`; see
/// `clone_runner.dart`). Internal only: complexity findings come from
/// saropa_lints.
library;

import 'dart:math' as math;

import '../models.dart';
import 'function_metrics.dart';
import 'metrics_collector.dart' show packPosition;

/// Complexity of a range, estimated from the decision points inside it.
class BlockComplexity {
  const BlockComplexity({
    required this.cyclomatic,
    required this.lines,
    this.function,
  });

  /// Nothing known (file not indexed or range outside any function).
  static const BlockComplexity unknown = BlockComplexity(
    cyclomatic: 1,
    lines: 0,
  );

  /// 1 + decision points inside the range (closures excluded).
  final int cyclomatic;

  /// Line span of the queried range.
  final int lines;

  /// Innermost enclosing function, null when unknown.
  final FunctionMetrics? function;

  bool get isKnown => function != null;

  /// Ranking weight `1 + log2(cyclomatic)` (always >= 1; 1 when unknown).
  double get weight => 1 + math.log(cyclomatic < 1 ? 1 : cyclomatic) / math.ln2;
}

/// Index of [FileMetrics] keyed by file path (as given to the collector).
class MetricsIndex {
  MetricsIndex([Iterable<FileMetrics> files = const <FileMetrics>[]]) {
    files.forEach(add);
  }

  final Map<String, FileMetrics> _files = <String, FileMetrics>{};
  final Map<String, List<int>> _starts = <String, List<int>>{};

  /// Adds or replaces a file.
  void add(FileMetrics fm) {
    final sorted = [...fm.functions]
      ..sort(
        (a, b) => _key(
          a.range.startLine,
          a.range.startCol,
        ).compareTo(_key(b.range.startLine, b.range.startCol)),
      );
    final sortedFm = FileMetrics(
      file: fm.file,
      functions: sorted,
      parseErrors: fm.parseErrors,
    );
    _files[fm.file] = sortedFm;
    _starts[fm.file] = <int>[
      for (final f in sorted) _key(f.range.startLine, f.range.startCol),
    ];
  }

  Iterable<String> get files => _files.keys;
  int get functionCount =>
      _files.values.fold(0, (n, f) => n + f.functions.length);
  FileMetrics? file(String path) => _files[path];

  /// Innermost function whose range contains [r], or null.
  FunctionMetrics? functionAt(String file, Range r) {
    final fm = _files[file];
    final starts = _starts[file];
    if (fm == null || starts == null || starts.isEmpty) return null;
    final key = _key(r.startLine, r.startCol);
    var lo = 0;
    var hi = starts.length - 1;
    var idx = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (starts[mid] <= key) {
        idx = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    // Functions do not nest, but a range may begin before the first one.
    for (var i = idx; i >= 0 && i >= idx - 1; i--) {
      final f = fm.functions[i];
      if (_contains(f.range, r)) return f;
    }
    return null;
  }

  /// Complexity of [r] inside [file]. A range covering the whole function
  /// returns that function's own numbers; otherwise decision points inside the
  /// range are summed.
  BlockComplexity complexityOf(String file, Range r) {
    final f = functionAt(file, r);
    if (f == null) return BlockComplexity.unknown;
    final lines = r.endLine - r.startLine + 1;
    if (r.startLine <= f.range.startLine && r.endLine >= f.range.endLine) {
      return BlockComplexity(
        cyclomatic: f.cyclomatic,
        lines: lines,
        function: f,
      );
    }
    final from = packPosition(r.startLine, r.startCol);
    final to = packPosition(r.endLine, r.endCol);
    var cyc = 0;
    final p = f.points;
    for (var i = 0; i + 1 < p.length; i += 2) {
      final pos = p[i];
      if (pos < from) continue;
      if (pos >= to) break;
      cyc += p[i + 1];
    }
    return BlockComplexity(
      cyclomatic: 1 + (cyc ~/ 100),
      lines: lines,
      function: f,
    );
  }

  static int _key(int line, int col) => packPosition(line, col);

  static bool _contains(Range outer, Range inner) {
    final os = _key(outer.startLine, outer.startCol);
    final oe = _key(outer.endLine, outer.endCol);
    final is_ = _key(inner.startLine, inner.startCol);
    final ie = _key(inner.endLine, inner.endCol);
    return os <= is_ && ie <= oe;
  }
}
