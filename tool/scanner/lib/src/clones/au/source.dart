/// Source access helpers for the anti-unifier: parsing with retained positions,
/// source text of a node, and normalised (token-joined) text.
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';

/// Any analyzer AST node. The unifier works on analyzer nodes directly.
typedef AstNodeLike = AstNode;

final Expando<String> _sources = Expando<String>('au.source');

/// Parses [source] (no diagnostics thrown) and remembers the text so the
/// unifier can slice binding text for nodes of the returned unit.
CompilationUnit parseAu(String source, {String path = 'au.dart'}) {
  final r = parseString(content: source, throwIfDiagnostics: false, path: path);
  _sources[r.unit] = source;
  return r.unit;
}

/// Source text of the compilation unit that owns [n]. Falls back to a
/// token-level reconstruction (whitespace flattened) for units that were not
/// produced by [parseAu].
String sourceOf(AstNode n) {
  final root = n.root;
  final known = _sources[root];
  if (known != null) return known;
  final text = _reconstruct(root);
  _sources[root] = text;
  return text;
}

String _reconstruct(AstNode root) {
  final len = root.end;
  final buf = List<int>.filled(len, 0x20);
  void put(int off, String s) {
    for (var i = 0; i < s.length && off + i < len; i++) {
      buf[off + i] = s.codeUnitAt(i);
    }
  }

  Token? t = root.beginToken;
  while (t != null) {
    Token? c = t.precedingComments;
    while (c != null) {
      put(c.offset, c.lexeme);
      c = c.next;
    }
    if (t.type == TokenType.EOF) break;
    put(t.offset, t.lexeme);
    t = t.next;
  }
  return String.fromCharCodes(buf);
}

/// Tokens of [n] joined by single spaces: formatting- and comment-insensitive.
String normText(AstNode n) {
  final b = StringBuffer();
  Token t = n.beginToken;
  final end = n.endToken;
  var first = true;
  while (true) {
    if (!first) b.write(' ');
    first = false;
    b.write(t.lexeme);
    if (identical(t, end) || t.next == null) break;
    t = t.next!;
  }
  return b.toString();
}

/// Joins the normalised text of [nodes] (statement runs).
String normTexts(Iterable<AstNode> nodes) => nodes.map(normText).join(' ');

/// Number of non-blank lines of [s].
int locOf(String s) =>
    s.split('\n').where((l) => l.trim().isNotEmpty).length;
