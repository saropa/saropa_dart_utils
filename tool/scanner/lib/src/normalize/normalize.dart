/// AST-assisted canonical token stream (see plans/scanner/ARCHITECTURE.md).
///
/// Comments and whitespace are dropped, local variables / parameters are
/// renamed to positional `$0, $1 ...` by first use, declared types and
/// `final`/`var` are stripped, trailing commas, `this.` and redundant
/// parentheses are removed and `null != a` is rewritten to `a != null`.
library;

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:analyzer/dart/analysis/utilities.dart';

import '../canon/canon.dart';

/// Literal values kept verbatim in the exact stream (catalog significant).
const Set<String> significantLiterals = <String>{
  '0', '1', '2', '3', '4', '7', '10', '12', '24', '60', '100', '1000', //
  '0.0', '1.0', '0.5', "''", '""',
};

/// Options controlling normalisation.
class NormalizeOptions {
  const NormalizeOptions({
    this.renameLocals = true,
    this.canon = CanonLevel.cl0,
    this.typeMode = TypeMode.declared,
    this.extensions = const <String, Set<String>>{},
  });

  /// Canonicalisation level (see lib/src/canon). [CanonLevel.cl0] (default)
  /// leaves the token stream, hashes and baselines exactly as before.
  final CanonLevel canon;

  /// Type facts available to typed canon rules.
  final TypeMode typeMode;

  /// Extra extension name -> member names for the extension/static rule.
  final Map<String, Set<String>> extensions;

  /// Rename locals/params to `$0..`. Disable for catalog matching so that
  /// captured text can be copied back into replacements.
  final bool renameLocals;
}

/// One canonical token with its position in the original source.
class CanonToken {
  const CanonToken({
    required this.text,
    required this.abstractText,
    required this.offset,
    required this.end,
    String? hashText,
  }) : _hashText = hashText;

  final String? _hashText;

  /// Text fed to exact hashing: [text], except that an interpolated string
  /// also carries its (local-renamed) interpolation expressions, so `'v $a'`
  /// and `'v $b'` do not collide. Matchers keep reading [text].
  String get hashText => _hashText ?? text;

  /// Text used by exact hashing (significant literals keep their value).
  final String text;

  /// Text used by structural hashing (every literal abstracted).
  final String abstractText;
  final int offset;
  final int end;

  @override
  String toString() => text;
}

/// Token index range `[start, end)` of one statement.
class StatementSpan {
  const StatementSpan(this.start, this.end);
  final int start;
  final int end;
}

/// Result of normalising one source file.
class NormalizedUnit {
  NormalizedUnit({
    required this.source,
    required this.tokens,
    required this.statements,
    required this.lineInfo,
    required this.hasErrors,
    this.droppedParens = const <int>[],
    this.commentRanges = const <(int, int)>[],
    this.stringTextRanges = const <(int, int)>[],
  });

  final String source;
  final List<CanonToken> tokens;

  /// Statements found inside blocks, outermost first (document order).
  final List<StatementSpan> statements;
  final LineInfo lineInfo;
  final bool hasErrors;

  /// Sorted source offsets of parentheses the normaliser dropped as
  /// redundant. A token span whose source slice does not contain a balanced
  /// subset of these maps to an unbalanced slice (see [slicePairsBalanced]).
  final List<int> droppedParens;

  /// Sorted, disjoint `[start, end)` ranges of comments.
  final List<(int, int)> commentRanges;

  /// Sorted, disjoint `[start, end)` ranges of literal string text (not the
  /// code inside `${...}` interpolations).
  final List<(int, int)> stringTextRanges;

  /// True when [off] lies inside a comment.
  bool inComment(int off) => _inRanges(commentRanges, off, 0);

  /// True when [off] lies strictly inside string literal text (the opening
  /// quote itself does not count, so a match starting at a literal is kept).
  bool inStringText(int off) => _inRanges(stringTextRanges, off, 1);

  /// True when the dropped redundant parentheses within source `[from, to)`
  /// pair up (never closing before opening, equal counts).
  bool slicePairsBalanced(int from, int to) {
    var lo = _lowerBound(droppedParens, from);
    var depth = 0;
    while (lo < droppedParens.length && droppedParens[lo] < to) {
      depth += source.codeUnitAt(droppedParens[lo]) == 0x28 ? 1 : -1;
      if (depth < 0) return false;
      lo++;
    }
    return depth == 0;
  }

  /// Original source text covered by tokens `[from, to)`.
  String textOf(int from, int to) {
    if (to <= from || from >= tokens.length) return '';
    return source.substring(tokens[from].offset, tokens[to - 1].end);
  }
}

int _lowerBound(List<int> a, int x) {
  var lo = 0;
  var hi = a.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (a[mid] < x) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

bool _inRanges(List<(int, int)> r, int off, int skipFirst) {
  var lo = 0;
  var hi = r.length - 1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    final x = r[mid];
    if (off < x.$1 + skipFirst) {
      hi = mid - 1;
    } else if (off >= x.$2) {
      lo = mid + 1;
    } else {
      return true;
    }
  }
  return false;
}

/// Line table that treats LF, CRLF and a lone CR as line breaks (the
/// analyzer's own table ignores a lone CR).
LineInfo _lineInfoOf(String source) {
  final starts = <int>[0];
  for (var i = 0; i < source.length; i++) {
    final c = source.codeUnitAt(i);
    if (c == 10) {
      starts.add(i + 1);
    } else if (c == 13) {
      if (i + 1 < source.length && source.codeUnitAt(i + 1) == 10) i++;
      starts.add(i + 1);
    }
  }
  return LineInfo(starts);
}

/// Parses [source] (no resolution) and returns its canonical token stream.
NormalizedUnit normalizeSource(
  String source, {
  NormalizeOptions options = const NormalizeOptions(),
}) {
  final result = parseString(content: source, throwIfDiagnostics: false);
  final unit = result.unit;
  final info = _Collector();
  unit.accept(info);

  final comments = <(int, int)>[];
  for (Token? c = unit.beginToken; c != null; c = c.isEof ? null : c.next) {
    for (Token? cm = c.precedingComments; cm != null; cm = cm.next) {
      comments.add((cm.offset, cm.end));
    }
  }
  comments.sort((a, b) => a.$1.compareTo(b.$1));
  final dropped = <int>[];

  // Declared locals per top-level member scope.
  final renamers = <_Scope>[...info.scopes];

  final out = <CanonToken>[];
  // Maps offset of first token of a statement -> token index (for spans).
  final stmtStartIdx = <int, int>{};
  final stmtEndOffsets = <int, int>{};

  Token? t = unit.beginToken;
  _Scope? scope;
  Map<String, int> localIdx = {};
  int scopeCursor = 0;
  renamers.sort((a, b) => a.start.compareTo(b.start));
  Token? prev;
  final merged = _merge(info.skipRanges);
  var rangeIdx = 0;
  // CL1+: members are canonicalised up front; their original tokens are
  // skipped in the loop below and the canonical ones inserted in their place.
  final segs = options.canon == CanonLevel.cl0
      ? const <_CanonSeg>[]
      : _canonSegments(unit, options);
  var segIdx = 0;
  final canonSpans = <StatementSpan>[];

  while (t != null && !t.isEof) {
    final off = t.offset;
    if (segIdx < segs.length && off >= segs[segIdx].start) {
      final sg = segs[segIdx++];
      final base = out.length;
      out.addAll(sg.tokens);
      for (final sp in sg.spans) {
        canonSpans.add(StatementSpan(base + sp.$1, base + sp.$2));
      }
      while (t != null && !t.isEof && t.offset < sg.end) {
        prev = t;
        t = t.next;
      }
      continue;
    }
    // Scope switching.
    if (scope != null && off >= scope.end) {
      scope = null;
      localIdx = {};
    }
    if (scope == null) {
      while (scopeCursor < renamers.length &&
          renamers[scopeCursor].end <= off) {
        scopeCursor++;
      }
      if (scopeCursor < renamers.length && renamers[scopeCursor].start <= off) {
        scope = renamers[scopeCursor];
        localIdx = {};
      }
    }

    if (info.stmtStarts.contains(off)) stmtStartIdx[off] = out.length;
    while (rangeIdx < merged.length && merged[rangeIdx].$2 <= off) {
      rangeIdx++;
    }
    final inSkipRange = rangeIdx < merged.length && merged[rangeIdx].$1 <= off;
    final isSkippedParen = info.skipOffsets.contains(off);
    if (isSkippedParen) dropped.add(off);
    if (inSkipRange || isSkippedParen) {
      prev = t;
      t = t.next;
      continue;
    }

    // String literals collapse into a single token.
    final strEnd = info.stringRanges[off];
    if (strEnd != null) {
      final raw = source.substring(off, strEnd);
      final simple = info.simpleStrings.contains(off);
      final value = simple ? _canonString(raw) : null;
      final exact = value != null && significantLiterals.contains(value)
          ? value
          : (simple ? 'STR' : 'STRI');
      // Skip tokens inside the literal; for an interpolated one remember the
      // interpolation expression tokens (renamed like code outside the string).
      final inner = <String>[];
      var n = t.next;
      Token? ip = t;
      while (n != null && !n.isEof && n.offset < strEnd) {
        final nt = n.type;
        if (!simple &&
            nt != TokenType.STRING &&
            nt != TokenType.STRING_INTERPOLATION_EXPRESSION &&
            nt != TokenType.STRING_INTERPOLATION_IDENTIFIER &&
            nt != TokenType.CLOSE_CURLY_BRACKET) {
          var piece = n.lexeme;
          if (options.renameLocals &&
              scope != null &&
              nt == TokenType.IDENTIFIER &&
              scope.names.contains(piece) &&
              !(ip != null &&
                  (ip.type == TokenType.PERIOD ||
                      ip.type == TokenType.QUESTION_PERIOD ||
                      ip.type == TokenType.PERIOD_PERIOD))) {
            piece = '\$${localIdx.putIfAbsent(piece, () => localIdx.length)}';
          }
          inner.add(piece);
        }
        ip = n;
        n = n.next;
      }
      out.add(
        CanonToken(
          text: exact,
          abstractText: 'STR',
          offset: off,
          end: strEnd,
          hashText: inner.isEmpty ? null : '$exact{${inner.join(' ')}}',
        ),
      );
      prev = t;
      t = n;
      continue;
    }

    final type = t.type;
    final lexeme = t.lexeme;
    String text = lexeme;
    String abs = lexeme;

    if (type == TokenType.INT ||
        type == TokenType.DOUBLE ||
        type == TokenType.HEXADECIMAL) {
      final kind = type == TokenType.DOUBLE ? 'DBL' : 'INT';
      abs = kind;
      text = significantLiterals.contains(lexeme) ? lexeme : kind;
    } else if (type == TokenType.COMMA) {
      final nx = t.next;
      if (nx != null &&
          (nx.type == TokenType.CLOSE_PAREN ||
              nx.type == TokenType.CLOSE_SQUARE_BRACKET ||
              nx.type == TokenType.CLOSE_CURLY_BRACKET)) {
        prev = t;
        t = t.next;
        continue;
      }
    } else if (lexeme == 'this' && t.next?.type == TokenType.PERIOD) {
      // drop `this` and the dot that follows
      prev = t.next;
      t = t.next!.next;
      continue;
    } else if ((lexeme == 'final' || lexeme == 'var' || lexeme == 'late') &&
        type.isKeyword) {
      prev = t;
      t = t.next;
      continue;
    } else if (options.renameLocals &&
        scope != null &&
        type == TokenType.IDENTIFIER &&
        scope.names.contains(lexeme) &&
        !info.labelOffsets.contains(off) &&
        !(prev != null &&
            (prev.type == TokenType.PERIOD ||
                prev.type == TokenType.QUESTION_PERIOD ||
                prev.type == TokenType.PERIOD_PERIOD))) {
      final idx = localIdx.putIfAbsent(lexeme, () => localIdx.length);
      text = abs = '\$$idx';
    }

    if (info.declNames.contains(off)) text = abs = r'$fn';
    out.add(CanonToken(text: text, abstractText: abs, offset: off, end: t.end));
    if (info.stmtEnds.containsKey(t.end)) stmtEndOffsets[t.end] = out.length;
    prev = t;
    t = t.next;
  }

  _swapNullFirst(out);

  // Re-resolve statement spans after the swap (indexes only move within a
  // statement, so token counts are unchanged).
  var spans = <StatementSpan>[];
  for (final s in info.statements) {
    final a = stmtStartIdx[s.$1];
    final b = stmtEndOffsets[s.$2];
    if (a != null && b != null && b > a) spans.add(StatementSpan(a, b));
  }
  if (canonSpans.isNotEmpty) {
    spans = <StatementSpan>[...spans, ...canonSpans]
      ..sort((x, y) {
        final c = x.start.compareTo(y.start);
        return c != 0 ? c : y.end.compareTo(x.end);
      });
  }

  return NormalizedUnit(
    source: source,
    tokens: out,
    statements: spans,
    lineInfo: _lineInfoOf(source),
    hasErrors: result.errors.isNotEmpty,
    droppedParens: dropped,
    commentRanges: comments,
    stringTextRanges: _merge(info.textRanges),
  );
}

List<(int, int)> _merge(List<(int, int)> ranges) {
  final sorted = [...ranges]..sort((a, b) => a.$1.compareTo(b.$1));
  final out = <(int, int)>[];
  for (final r in sorted) {
    if (out.isNotEmpty && r.$1 <= out.last.$2) {
      if (r.$2 > out.last.$2) out[out.length - 1] = (out.last.$1, r.$2);
    } else {
      out.add(r);
    }
  }
  return out;
}

String _canonString(String raw) {
  var s = raw;
  if (s.startsWith('r')) s = s.substring(1);
  if (s.length >= 6 && (s.startsWith("'''") || s.startsWith('"""'))) {
    return s.substring(3, s.length - 3).isEmpty ? "''" : 'STR';
  }
  if (s.length == 2) return "''";
  return 'STR';
}

/// Rewrites `null != X` / `null == X` (X a single token) to `X != null`.
void _swapNullFirst(List<CanonToken> toks) {
  for (var i = 0; i + 2 < toks.length; i++) {
    if (toks[i].text == 'null' &&
        (toks[i + 1].text == '!=' || toks[i + 1].text == '==')) {
      final x = toks[i + 2];
      final after = i + 3 < toks.length ? toks[i + 3].text : '';
      final single =
          after != '.' && after != '(' && after != '[' && after != '?.';
      final xIsAtom =
          RegExp(r'^[\$A-Za-z_]').hasMatch(x.text) && x.text != 'null';
      final before = i > 0 ? toks[i - 1].text : '';
      final tight =
          before == '' ||
          const {
            '(',
            '&&',
            '||',
            '?',
            ':',
            '=',
            ',',
            '{',
            ';',
            'return',
            '=>',
            '!',
          }.contains(before);
      if (single && xIsAtom && tight) {
        final op = toks[i + 1];
        final n = toks[i];
        toks[i] = x;
        toks[i + 1] = op;
        toks[i + 2] = n;
      }
    }
  }
}

class _Scope {
  _Scope(this.start, this.end);
  final int start;
  final int end;
  final Set<String> names = <String>{};
}

class _Collector extends RecursiveAstVisitor<void> {
  final List<_Scope> scopes = <_Scope>[];
  final Set<int> skipOffsets = <int>{};
  final List<(int, int)> skipRanges = <(int, int)>[];
  final Map<int, int> stringRanges = <int, int>{};
  final Set<int> simpleStrings = <int>{};
  final List<(int, int)> textRanges = <(int, int)>[];
  final Set<int> labelOffsets = <int>{};
  final Set<int> declNames = <int>{};
  final Set<int> stmtStarts = <int>{};
  final Map<int, int> stmtEnds = <int, int>{};
  final List<(int, int)> statements = <(int, int)>[];
  _Scope? _cur;

  void _member(AstNode n) {
    final prev = _cur;
    _cur = _Scope(n.offset, n.end);
    scopes.add(_cur!);
    n.visitChildren(this);
    _cur = prev;
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    declNames.add(node.name.offset);
    _skipType(node.returnType);
    _member(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (_cur != null) {
      // local function: name is a local
      _cur!.names.add(node.name.lexeme);
      super.visitFunctionDeclaration(node);
      return;
    }
    declNames.add(node.name.offset);
    _skipType(node.returnType);
    _member(node);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) =>
      _member(node);

  @override
  void visitVariableDeclarationList(VariableDeclarationList node) {
    _skipType(node.type);
    if (_cur != null) {
      for (final v in node.variables) {
        _cur!.names.add(v.name.lexeme);
      }
    }
    super.visitVariableDeclarationList(node);
  }

  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    // Fields are not locals; still strip types.
    _skipType(node.fields.type);
    super.visitFieldDeclaration(node);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter node) {
    _skipType(node.type);
    final n = node.name;
    if (n != null && _cur != null) _cur!.names.add(n.lexeme);
    super.visitSimpleFormalParameter(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    _skipType(node.type);
    _cur?.names.add(node.name.lexeme);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitCatchClause(CatchClause node) {
    _skipType(node.exceptionType);
    final e = node.exceptionParameter;
    final s = node.stackTraceParameter;
    if (e != null) _cur?.names.add(e.name.lexeme);
    if (s != null) _cur?.names.add(s.name.lexeme);
    super.visitCatchClause(node);
  }

  @override
  void visitLabel(Label node) {
    labelOffsets.add(node.label.offset);
    super.visitLabel(node);
  }

  @override
  void visitBlock(Block node) {
    for (final s in node.statements) {
      statements.add((s.offset, s.end));
      stmtStarts.add(s.offset);
      stmtEnds[s.end] = s.offset;
    }
    super.visitBlock(node);
  }

  @override
  void visitParenthesizedExpression(ParenthesizedExpression node) {
    final e = node.expression;
    if (e is SimpleIdentifier ||
        e is Literal && e is! StringInterpolation ||
        e is PrefixedIdentifier ||
        e is PropertyAccess ||
        e is MethodInvocation ||
        e is IndexExpression ||
        e is ParenthesizedExpression) {
      skipOffsets.add(node.leftParenthesis.offset);
      skipOffsets.add(node.rightParenthesis.offset);
    }
    super.visitParenthesizedExpression(node);
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    textRanges.add((node.offset, node.end));
    _string(node, simple: true);
  }

  @override
  void visitInterpolationString(InterpolationString node) {
    textRanges.add((node.offset, node.end));
    super.visitInterpolationString(node);
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    _string(node, simple: false);
    super.visitStringInterpolation(node);
  }

  @override
  void visitAdjacentStrings(AdjacentStrings node) {
    _string(node, simple: false);
    super.visitAdjacentStrings(node);
  }

  void _string(StringLiteral node, {required bool simple}) {
    // Keep the outermost literal only.
    for (final e in stringRanges.entries) {
      if (node.offset >= e.key && node.end <= e.value) return;
    }
    stringRanges[node.offset] = node.end;
    if (simple) simpleStrings.add(node.offset);
  }

  void _skipType(TypeAnnotation? t) {
    if (t != null) skipRanges.add((t.offset, t.end));
  }
}

// ---------------------------------------------------------------- canon (CL1+)
class _MemberFinder extends RecursiveAstVisitor<void> {
  final List<AstNode> members = <AstNode>[];

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (node.parent is CompilationUnit) {
      members.add(node);
      return;
    }
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) => members.add(node);

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) =>
      members.add(node);
}

class _CanonSeg {
  _CanonSeg(this.start, this.end, this.tokens, this.spans);
  final int start;
  final int end;
  final List<CanonToken> tokens;
  final List<(int, int)> spans;
}

/// Canonicalises every function / method / constructor (rules of
/// lib/src/canon). Members that fail keep their plain tokens (no segment).
List<_CanonSeg> _canonSegments(CompilationUnit unit, NormalizeOptions options) {
  final finder = _MemberFinder();
  unit.accept(finder);
  final copts = CanonOptions(
    level: options.canon,
    typeMode: options.typeMode,
    extensions: options.extensions,
    includeMetadata: true,
  );
  final out = <_CanonSeg>[];
  var lastEnd = -1;
  for (final m in finder.members) {
    if (m.offset < lastEnd) continue;
    try {
      final r = canonicalizeMember(m, options: copts);
      out.add(
        _CanonSeg(
          m.offset,
          m.end,
          _canonTokens(r, options.renameLocals),
          r.spans,
        ),
      );
      lastEnd = m.end;
    } on Object {
      continue;
    }
  }
  return out;
}

List<CanonToken> _canonTokens(CanonResult r, bool rename) {
  final out = <CanonToken>[];
  final localIdx = <String, int>{};
  var lastOff = 0;
  var lastEnd = 0;
  PTok? prev;
  for (final t in r.toks) {
    final off = t.off < lastOff ? lastOff : t.off;
    var end = t.end < lastEnd ? lastEnd : t.end;
    if (end < off) end = off;
    lastOff = off;
    lastEnd = end;
    var text = t.lex;
    var abs = t.lex;
    if (t.kind == kInt) {
      abs = 'INT';
      text = significantLiterals.contains(t.lex) ? t.lex : 'INT';
    } else if (t.kind == kDouble) {
      abs = 'DBL';
      text = significantLiterals.contains(t.lex) ? t.lex : 'DBL';
    } else if (t.kind == kStr) {
      abs = 'STR';
      text = (t.lex == "''" || t.lex == '""') ? "''" : 'STR';
    } else if (t.member) {
      text = abs = r'$fn';
    } else if (t.kind == kIdent &&
        rename &&
        !t.label &&
        r.locals.contains(t.lex)) {
      final pl = prev?.lex;
      if (!(pl == '.' || pl == '?.' || pl == '..' || pl == '?..')) {
        final idx = localIdx.putIfAbsent(t.lex, () => localIdx.length);
        text = abs = '\$$idx';
      }
    }
    out.add(CanonToken(text: text, abstractText: abs, offset: off, end: end));
    prev = t;
  }
  return out;
}
