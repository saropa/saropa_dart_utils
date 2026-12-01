/// Canonicalization of Dart functions into token streams (names, comments and
/// spacing ignored). Swappable behind [BlockNormalizer].
library;

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import '../canon/canon.dart';

/// One canonical token.
class NormToken {
  NormToken({
    required this.exact,
    required this.struct,
    required this.offset,
    required this.end,
    this.local,
    this.litKind,
    this.isDecl = false,
    this.isFree = false,
    this.canonFired = 0,
    this.canonD = 0,
  });

  /// Text used for exact (Type-1/2) comparison. Locals are `\$L` placeholders
  /// renumbered per slice by the hasher.
  final String exact;

  /// Text with literals and free identifiers abstracted.
  final String struct;
  final int offset;
  final int end;

  /// Original name when this token is a local variable / parameter.
  final String? local;

  /// `int`, `double`, `String`, `bool` for literals, else null.
  final String? litKind;
  final bool isDecl;

  /// A free (non-local, non-callee, lowercase) identifier.
  final bool isFree;

  bool get isLocal => local != null;

  /// Canonicalisation (CL1+): bitset of rules (see `canonRules`, bit = 1 <<
  /// rule id) that fired anywhere in the enclosing function. 0 at CL0.
  final int canonFired;

  /// Subset of [canonFired] that fired as detection-only (D). A clone
  /// cluster is replaceable only if this is 0 for every member's tokens.
  final int canonD;
}

/// Turns a function-like AST node into canonical tokens.
abstract interface class BlockNormalizer {
  /// [function] is a FunctionDeclaration or MethodDeclaration (or constructor).
  List<NormToken> normalize(AstNode function);
}

const Set<String> _keepLower = <String>{
  'int',
  'double',
  'bool',
  'num',
  'dynamic',
  'void',
  'var',
  'async',
  'await',
  'sync',
  'yield',
  'show',
  'hide',
  'on',
  'of',
  'get',
  'set',
  'late',
  'required',
  'covariant',
  'factory',
  'operator',
  'extension',
  'static',
  'super',
  'this',
  'null',
  'true',
  'false',
};

/// Default analyzer-token based normalizer.
class DefaultBlockNormalizer implements BlockNormalizer {
  const DefaultBlockNormalizer();

  @override
  List<NormToken> normalize(AstNode function) {
    final collector = _DeclCollector();
    function.accept(collector);

    final out = <NormToken>[];
    Token? t = function is AnnotatedNode
        ? function.firstTokenAfterCommentAndMetadata
        : function.beginToken;
    final Token last = function.endToken;
    Token? prev;
    while (t != null) {
      final Token? next = t.next;
      final String lex = t.lexeme;
      final bool isLast = identical(t, last);
      Token? nxt = isLast ? null : next;
      if (nxt != null && nxt.type == TokenType.EOF) nxt = null;

      bool skip =
          collector.skipOffsets.contains(t.offset) ||
          collector.typeRanges.any((r) => t!.offset >= r[0] && t.end <= r[1]);
      if (!skip) {
        if (lex == 'final' || lex == 'var' || lex == 'new') {
          skip = true;
        } else if (lex == 'this' && nxt?.lexeme == '.') {
          skip = true;
        } else if (lex == '.' && prev?.lexeme == 'this') {
          skip = true;
        } else if (lex == ',' &&
            nxt != null &&
            (nxt.lexeme == ')' || nxt.lexeme == ']' || nxt.lexeme == '}')) {
          skip = true;
        }
      }
      if (!skip) {
        out.add(_convert(t, prev, nxt, collector));
      }
      prev = t;
      if (isLast) break;
      t = next;
      if (t == null || t.type == TokenType.EOF) break;
    }
    return out;
  }

  NormToken _convert(
    Token t,
    Token? prev,
    Token? next,
    _DeclCollector collector,
  ) {
    final String lex = t.lexeme;
    final TokenType type = t.type;
    if (type == TokenType.INT || type == TokenType.HEXADECIMAL) {
      return NormToken(
        exact: 'i:$lex',
        struct: '<int>',
        offset: t.offset,
        end: t.end,
        litKind: 'int',
      );
    }
    if (type == TokenType.DOUBLE) {
      return NormToken(
        exact: 'd:$lex',
        struct: '<double>',
        offset: t.offset,
        end: t.end,
        litKind: 'double',
      );
    }
    if (type == TokenType.STRING) {
      return NormToken(
        exact: 's:$lex',
        struct: '<str>',
        offset: t.offset,
        end: t.end,
        litKind: 'String',
      );
    }
    if (lex == 'true' || lex == 'false') {
      return NormToken(
        exact: 'b:$lex',
        struct: '<bool>',
        offset: t.offset,
        end: t.end,
        litKind: 'bool',
      );
    }
    if (type == TokenType.IDENTIFIER) {
      final bool afterDot = prev?.lexeme == '.' || prev?.lexeme == '?.';
      if (!afterDot && collector.locals.contains(lex)) {
        return NormToken(
          exact: r'$L',
          struct: r'$L',
          offset: t.offset,
          end: t.end,
          local: lex,
          isDecl: collector.declOffsets.contains(t.offset),
        );
      }
      final bool callee = next?.lexeme == '(' || next?.lexeme == '<';
      final bool label = next?.lexeme == ':' && prev?.lexeme != '?';
      final String bare = lex.startsWith('_') ? lex.substring(1) : lex;
      final bool lower =
          bare.isNotEmpty &&
          bare[0].toLowerCase() == bare[0] &&
          bare[0].toUpperCase() != bare[0];
      final bool free =
          !afterDot && !callee && !label && lower && !_keepLower.contains(lex);
      return NormToken(
        exact: 'id:$lex',
        struct: free ? '<id>' : 'id:$lex',
        offset: t.offset,
        end: t.end,
        isFree: free,
      );
    }
    return NormToken(exact: lex, struct: lex, offset: t.offset, end: t.end);
  }
}

class _DeclCollector extends RecursiveAstVisitor<void> {
  final Set<String> locals = <String>{};
  final Set<int> declOffsets = <int>{};
  final Set<int> skipOffsets = <int>{};
  final List<List<int>> typeRanges = <List<int>>[];

  void _decl(Token name) {
    locals.add(name.lexeme);
    declOffsets.add(name.offset);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    // Only the outermost function's name is skipped (see below); nested
    // local functions are treated as locals.
    if (node.parent is FunctionDeclarationStatement) {
      _decl(node.name);
    } else {
      skipOffsets.add(node.name.offset);
    }
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    skipOffsets.add(node.name.offset);
    super.visitMethodDeclaration(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    _decl(node.name);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitVariableDeclarationList(VariableDeclarationList node) {
    final TypeAnnotation? ty = node.type;
    if (ty != null) typeRanges.add(<int>[ty.offset, ty.end]);
    super.visitVariableDeclarationList(node);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter node) {
    final Token? n = node.name;
    if (n != null) _decl(n);
    final TypeAnnotation? ty = node.type;
    if (ty != null) typeRanges.add(<int>[ty.offset, ty.end]);
    super.visitSimpleFormalParameter(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    _decl(node.name);
    final TypeAnnotation? ty = node.type;
    if (ty != null) typeRanges.add(<int>[ty.offset, ty.end]);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitCatchClauseParameter(CatchClauseParameter node) {
    _decl(node.name);
    super.visitCatchClauseParameter(node);
  }
}

/// Returns the normalizer for a canonicalisation level: the untouched
/// [DefaultBlockNormalizer] at CL0 (clone results unchanged), else a
/// [CanonBlockNormalizer].
BlockNormalizer blockNormalizerFor(CanonLevel level, {CanonOptions? options}) =>
    level == CanonLevel.cl0
    ? const DefaultBlockNormalizer()
    : CanonBlockNormalizer(
        options ?? CanonOptions(level: level, keepReturnType: true),
      );

/// Canonicalising normalizer (CL1+): applies the rewrite rules of
/// `lib/src/canon` to the function AST, then emits [NormToken]s with the
/// same conventions as [DefaultBlockNormalizer] (so exact/struct hashes
/// compose with the abstraction levels). Offsets of rewritten tokens are
/// clamped to be non-decreasing (the extractor binary-searches them).
/// Functions the canon layer cannot handle fall back to the default stream.
class CanonBlockNormalizer implements BlockNormalizer {
  CanonBlockNormalizer(this.options);

  final CanonOptions options;
  final DefaultBlockNormalizer _fallback = const DefaultBlockNormalizer();

  /// Functions that fell back to the default normalizer.
  int fallbacks = 0;

  /// Total rule-cap hits (must stay 0).
  int capHits = 0;

  /// Aggregate rule fire counts (rule id -> count).
  final Map<int, int> fireCounts = <int, int>{};

  @override
  List<NormToken> normalize(AstNode function) {
    final CanonResult r;
    try {
      r = canonicalizeMember(function, options: options);
    } on Object {
      fallbacks++;
      return _fallback.normalize(function);
    }
    capHits += r.capHits;
    r.fireCounts.forEach((k, v) => fireCounts[k] = (fireCounts[k] ?? 0) + v);
    return normTokensFromCanon(r.toks, r.locals, r.fired, r.dMask);
  }
}

/// Converts canonical [PTok]s to [NormToken]s (conventions of
/// [DefaultBlockNormalizer._convert]).
List<NormToken> normTokensFromCanon(
  List<PTok> toks,
  Set<String> locals,
  int fired,
  int dMask,
) {
  final out = <NormToken>[];
  var lastOff = 0;
  var lastEnd = 0;
  PTok? prev;
  for (var i = 0; i < toks.length; i++) {
    final t = toks[i];
    final next = i + 1 < toks.length ? toks[i + 1] : null;
    if (t.member) {
      prev = t;
      continue; // function name is skipped, as in the default stream
    }
    final off = t.off < lastOff ? lastOff : t.off;
    var end = t.end < lastEnd ? lastEnd : t.end;
    if (end < off) end = off;
    lastOff = off;
    lastEnd = end;
    final lex = t.lex;
    NormToken tok;
    if (t.kind == kInt) {
      tok = NormToken(
        exact: 'i:$lex',
        struct: '<int>',
        offset: off,
        end: end,
        litKind: 'int',
      );
    } else if (t.kind == kDouble) {
      tok = NormToken(
        exact: 'd:$lex',
        struct: '<double>',
        offset: off,
        end: end,
        litKind: 'double',
      );
    } else if (t.kind == kStr) {
      tok = NormToken(
        exact: 's:$lex',
        struct: '<str>',
        offset: off,
        end: end,
        litKind: 'String',
      );
    } else if (lex == 'true' || lex == 'false') {
      tok = NormToken(
        exact: 'b:$lex',
        struct: '<bool>',
        offset: off,
        end: end,
        litKind: 'bool',
      );
    } else if (t.kind == kIdent) {
      final pl = prev?.lex;
      final afterDot = pl == '.' || pl == '?.' || pl == '..' || pl == '?..';
      if (!afterDot && !t.label && locals.contains(lex)) {
        tok = NormToken(
          exact: r'$L',
          struct: r'$L',
          offset: off,
          end: end,
          local: lex,
          isDecl: t.decl,
        );
      } else {
        final callee = next?.lex == '(' || next?.lex == '<';
        final label = t.label || (next?.lex == ':' && pl != '?');
        final bare = lex.startsWith('_') ? lex.substring(1) : lex;
        final lower =
            bare.isNotEmpty &&
            bare[0].toLowerCase() == bare[0] &&
            bare[0].toUpperCase() != bare[0];
        final free =
            !afterDot &&
            !callee &&
            !label &&
            lower &&
            !_keepLower.contains(lex);
        tok = NormToken(
          exact: 'id:$lex',
          struct: free ? '<id>' : 'id:$lex',
          offset: off,
          end: end,
          isFree: free,
        );
      }
    } else {
      tok = NormToken(exact: lex, struct: lex, offset: off, end: end);
    }
    out.add(
      fired == 0
          ? tok
          : NormToken(
              exact: tok.exact,
              struct: tok.struct,
              offset: tok.offset,
              end: tok.end,
              local: tok.local,
              litKind: tok.litKind,
              isDecl: tok.isDecl,
              isFree: tok.isFree,
              canonFired: fired,
              canonD: dMask,
            ),
    );
    prev = t;
  }
  return out;
}
