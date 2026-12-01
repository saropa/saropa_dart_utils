/// `// saropa_scan:ignore <ruleId>[, <ruleId>]` handling.
library;

final RegExp _re = RegExp(r'//\s*saropa_scan:ignore(-file)?\b([^\n]*)');

/// Per-file suppression table.
class Suppressions {
  Suppressions._(this._fileRules, this._lineRules);

  factory Suppressions.parse(String source) {
    final fileRules = <String>{};
    final lineRules = <int, Set<String>>{};
    final lines = source.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final m = _re.firstMatch(lines[i]);
      if (m == null) continue;
      final ids = (m.group(2) ?? '')
          .split(RegExp(r'[,\s]+'))
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty && !s.startsWith('--'))
          .toSet();
      final rules = ids.isEmpty ? <String>{'*'} : ids;
      if (m.group(1) != null) {
        fileRules.addAll(rules);
      } else {
        lineRules.putIfAbsent(i + 1, () => <String>{}).addAll(rules);
      }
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
      _hit(_fileRules, ruleId) || _hit(_lineRules[line], ruleId) || _hit(_lineRules[line - 1], ruleId);
}
