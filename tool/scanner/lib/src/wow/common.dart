// Shared helpers for WS-E "wow" modules. Findings are plain
// Map<String, dynamic> following plans/scanner/ARCHITECTURE.md.
// Pure Dart (dart:core/convert/io only) so each module is self-contained.

import '../json_access.dart'; // jsonOpt: lint-clean map reads

/// Findings are the contract's plain maps.
typedef Finding = Map<String, dynamic>;

/// 64-bit FNV-1a hash of [input] (UTF-16 code units) as 16 hex chars.
/// Not cryptographic; used for cache keys and anonymised bucket ids.
String fnv1a64Hex(String input) {
  // 64-bit arithmetic wraps natively on the Dart VM.
  int h = 0xcbf29ce484222325;
  for (final int c in input.codeUnits) {
    h ^= c;
    h *= 0x100000001b3;
  }
  return h.toUnsigned(64).toRadixString(16).padLeft(16, '0');
}

/// File path of [f] ('' when absent), normalised to forward slashes.
String findingFile(Finding f) =>
    (jsonOpt<String>(f, 'file') ?? '').replaceAll(r'\', '/');

int _int(Object? v, int fallback) => v is int ? v : fallback;

/// Reads int [key] from the finding's optional `range` map; [fallback] when the
/// range or key is missing / not an int.
int _rangeInt(Finding f, String key, int fallback) {
  final Map<dynamic, dynamic>? r = jsonOpt<Map<dynamic, dynamic>>(f, 'range');
  if (r == null) return fallback;
  return _int(jsonOpt<Object>(r, key), fallback);
}

/// 1-based start line (1 when the range is missing).
int findingStartLine(Finding f) => _rangeInt(f, 'startLine', 1);

/// 1-based end line (falls back to start line).
int findingEndLine(Finding f) => _rangeInt(f, 'endLine', findingStartLine(f));

/// Number of source lines the finding spans.
int findingLoc(Finding f) {
  final int n = findingEndLine(f) - findingStartLine(f) + 1;
  return n < 1 ? 1 : n;
}

/// Replaceable finding = something a util could replace.
bool isReplaceable(Finding f) => f['kind'] == 'replaceable';

/// Builds a range map.
Map<String, int> makeRange(int sl, int sc, int el, int ec) => <String, int>{
      'startLine': sl,
      'startCol': sc,
      'endLine': el,
      'endCol': ec,
    };

/// Converts a string offset to (1-based line, 1-based col).
({int line, int col}) offsetToLineCol(String text, int offset) {
  int line = 1;
  int last = -1;
  final int end = offset > text.length ? text.length : offset;
  for (int i = 0; i < end; i++) {
    if (text.codeUnitAt(i) == 10) {
      line++;
      last = i;
    }
  }
  return (line: line, col: end - last);
}
