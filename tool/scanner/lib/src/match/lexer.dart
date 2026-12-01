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
