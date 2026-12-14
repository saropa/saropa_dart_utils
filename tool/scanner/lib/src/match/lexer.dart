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
/// pieces around them are blanked. On a lexer failure
/// [blankCommentsAndStringsFallback] is used, so decoys in comments/strings
/// still cannot hide a finding.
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
    // The front-end scanner exposes no specific failure type (malformed input
    // can surface as StateError/RangeError/etc.), so every failure is caught.
    // Returning the source unchanged would let comment/string decoys fake a
    // declaration and hide a real finding silently; the regex stripper never
    // throws.
    return blankCommentsAndStringsFallback(source);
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

/// One alternation, leftmost match wins, so a `//` inside a string literal is
/// consumed as part of the string and an apostrophe inside a comment is
/// consumed as part of the comment. Order matters within the string forms:
/// triple-quoted before single-quoted, otherwise `'''` would parse as an empty
/// string followed by a quote.
final RegExp _decoyRegex = RegExp(
  // Raw triple-quoted, then triple-quoted (backslash escapes a character).
  "r'''[\\s\\S]*?'''|r\"\"\"[\\s\\S]*?\"\"\""
  "|'''(?:\\\\[\\s\\S]|[\\s\\S])*?'''|\"\"\"(?:\\\\[\\s\\S]|[\\s\\S])*?\"\"\""
  // Raw single-line, then single-line with escapes.
  "|r'[^'\\n]*'|r\"[^\"\\n]*\""
  "|'(?:\\\\.|[^'\\\\\\n])*'|\"(?:\\\\.|[^\"\\\\\\n])*\""
  // Line comment (covers `///`), then non-nested block comment.
  r'|//[^\n]*|/\*[\s\S]*?\*/',
);

/// Regex-based stand-in for [blankCommentsAndStrings] used when the lexer
/// throws. Blanks `//` and `/* */` comments and plain, raw and triple-quoted
/// string literals, keeping newlines so offsets and lines are unchanged.
///
/// Deliberately conservative: a whole string is blanked including any `${...}`
/// interpolation (a missed suppression is harmless, a fake one hides a real
/// finding), and `/* */` is not nested, so a nested comment may leak its tail.
String blankCommentsAndStringsFallback(String source) {
  final chars = source.codeUnits.toList();
  for (final m in _decoyRegex.allMatches(source)) {
    _blankRange(chars, m.start, m.end - m.start);
  }
  return String.fromCharCodes(chars);
}
