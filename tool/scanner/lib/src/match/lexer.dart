/// Thin wrapper over the front-end lexer (the only internal analyzer import).
///
/// `_fe_analyzer_shared` is a transitive dependency pinned by pubspec.lock;
/// keep this single file as the only place that touches its `src/` layout.
library;

// ignore: depend_on_referenced_packages, implementation_imports
import 'package:_fe_analyzer_shared/src/scanner/scanner.dart' as fe;

/// Calls [visit] with each token's `(offset, length)` and lexeme getter
/// result lazily: [visit] receives offset, length and a thunk for the lexeme.
/// Throws when the lexer rejects the input (e.g. some non-ASCII identifiers);
/// callers fall back to a full parse.
void lexTokens(
  String source,
  void Function(int offset, int length, String Function() lexeme) visit,
) {
  var t = fe.scanString(source, includeComments: false).tokens;
  while (!t.isEof) {
    final tok = t;
    visit(tok.offset, tok.length, () => tok.lexeme);
    t = t.next!;
  }
}

/// Returns [source] with every comment and string-literal piece replaced by
/// spaces (newlines kept), so offsets and line numbers are unchanged.
///
/// Used by `isDeclaredCollection`: a declaration-shaped regex must not match
/// text inside `// Set<String> x;`, `/* */`, `///` doc comments or string
/// literals (raw, triple-quoted, multi-line). Interpolation expressions
/// (`${...}`) are real code tokens and are left intact; only the literal text
/// pieces around them are blanked. On a lexer failure the source is returned
/// unchanged (the pre-hardening behavior) rather than throwing.
String blankCommentsAndStrings(String source) {
  final chars = source.codeUnits.toList();
  try {
    var t = fe.scanString(source, includeComments: true).tokens;
    while (!t.isEof) {
      _blankComments(chars, t.precedingComments);
      // `STRING` covers whole literals and the text pieces between
      // interpolations; its type class is not exported, so compare by name.
      if (t.type.name == 'STRING') _blankRange(chars, t.offset, t.length);
      t = t.next!;
    }
    _blankComments(chars, t.precedingComments); // trailing comments before EOF
  } on Object {
    return source;
  }
  return String.fromCharCodes(chars);
}

/// Blanks each comment in the chain starting at [c].
void _blankComments(List<int> chars, fe.Token? c) {
  for (var n = c; n != null; n = n.next) {
    _blankRange(chars, n.offset, n.length);
  }
}

/// Overwrites `[offset, offset + length)` with spaces, keeping line breaks so
/// the line structure of the source survives.
void _blankRange(List<int> chars, int offset, int length) {
  final end = (offset + length).clamp(0, chars.length);
  for (var i = offset; i < end; i++) {
    if (chars[i] != 0x0A && chars[i] != 0x0D) chars[i] = 0x20;
  }
}
