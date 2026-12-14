/// `// saropa_scan:ignore <ruleId>[, <ruleId>]` handling, plus the standard
/// analyzer-style `// ignore: <ruleId>` / `// ignore_for_file: <ruleId>`.
library;

final RegExp _re = RegExp(
  r'(?<!/)//(?!/)\s*saropa_scan:ignore(-file)?\b([^\n]*)',
);
final RegExp _commentRe = RegExp(
  r'^//(?!/)\s*saropa_scan:ignore(-file)?\b([^\n]*)',
);

// Standard analyzer syntax (BUG-048). Editor quick-fixes and repo rules emit
// these, so they must work on scanner findings too. Group 1 = `_for_file`,
// group 2 = the id list (may carry a `-- reason` suffix).
final RegExp _stdRe = RegExp(
  r'(?<!/)//(?!/)\s*ignore(_for_file)?\s*:([^\n]*)',
);
final RegExp _stdCommentRe = RegExp(
  r'^//(?!/)\s*ignore(_for_file)?\s*:([^\n]*)',
);

/// Per-file suppression table.
class Suppressions {
  Suppressions._(this._fileRules, this._lineRules);

  /// Directives taken only from real `//` comment tokens ([comments] are
  /// `[start, end)` offsets, [lineOf] maps an offset to its 1-based line), so
  /// a directive inside a string literal or `///` doc comment does nothing.
  factory Suppressions.fromComments(
    String source,
    List<(int, int)> comments,
    int Function(int offset) lineOf,
  ) {
    final fileRules = <String>{};
    final lineRules = <int, Set<String>>{};
    for (final (a, b) in comments) {
      if (b - a < 4) continue;
      final text = source.substring(a, b);
      final m = _commentRe.firstMatch(text);
      if (m != null) _add(m, lineOf(a), fileRules, lineRules);
      final std = _stdCommentRe.firstMatch(text);
      if (std != null) _addStd(std, lineOf(a), fileRules, lineRules);
    }
    return Suppressions._(fileRules, lineRules);
  }

  static void _add(
    RegExpMatch m,
    int line,
    Set<String> fileRules,
    Map<int, Set<String>> lineRules,
  ) {
    final ids = (m.group(2) ?? '')
        .split(RegExp(r'[,\s]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && !s.startsWith('--'))
        .toSet();
    final rules = ids.isEmpty ? <String>{'*'} : ids;
    if (m.group(1) != null) {
      fileRules.addAll(rules);
    } else {
      lineRules.putIfAbsent(line, () => <String>{}).addAll(rules);
    }
  }

  /// Standard `ignore:` form. Unlike `saropa_scan:ignore`, an empty id list
  /// suppresses nothing (a bare `// ignore:` is not a wildcard), the
  /// `-- reason` suffix is cut off, and ids of other tools never match a
  /// scanner rule because matching is exact.
  static void _addStd(
    RegExpMatch m,
    int line,
    Set<String> fileRules,
    Map<int, Set<String>> lineRules,
  ) {
    final ids = (m.group(2) ?? '')
        .split('--')
        .first
        .split(RegExp(r'[,\s]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toSet();
    if (ids.isEmpty) return;
    if (m.group(1) != null) {
      fileRules.addAll(ids);
    } else {
      lineRules.putIfAbsent(line, () => <String>{}).addAll(ids);
    }
  }

  factory Suppressions.parse(String source) {
    final fileRules = <String>{};
    final lineRules = <int, Set<String>>{};
    final lines = source.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final m = _re.firstMatch(lines[i]);
      if (m != null) _add(m, i + 1, fileRules, lineRules);
      final std = _stdRe.firstMatch(lines[i]);
      if (std != null) _addStd(std, i + 1, fileRules, lineRules);
    }
    return Suppressions._(fileRules, lineRules);
  }

  final Set<String> _fileRules;
  final Map<int, Set<String>> _lineRules;

  bool _hit(Set<String>? s, String ruleId) =>
      s != null && (s.contains('*') || s.contains(ruleId));

  /// True when [ruleId] is suppressed for a finding starting at 1-based [line]
  /// (same line or the line directly above).
  bool isSuppressed(String ruleId, int line) =>
      _hit(_fileRules, ruleId) ||
      _hit(_lineRules[line], ruleId) ||
      _hit(_lineRules[line - 1], ruleId);
}
