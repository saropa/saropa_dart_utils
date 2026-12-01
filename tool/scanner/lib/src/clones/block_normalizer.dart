/// Canonicalization of Dart functions into token streams (names, comments and
/// spacing ignored). Swappable behind [BlockNormalizer].
library;

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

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
    Token? t = function.beginToken;
    final Token last = function.endToken;
    Token? prev;
    while (t != null) {
      final Token? next = t.next;
      final String lex = t.lexeme;
      final bool isLast = identical(t, last);
      Token? nxt = isLast ? null : next;
      if (nxt != null && nxt.type == TokenType.EOF) nxt = null;

      bool skip = collector.skipOffsets.contains(t.offset) ||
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
      Token t, Token? prev, Token? next, _DeclCollector collector) {
    final String lex = t.lexeme;
    final TokenType type = t.type;
    if (type == TokenType.INT || type == TokenType.HEXADECIMAL) {
      return NormToken(
          exact: 'i:$lex',
          struct: '<int>',
          offset: t.offset,
          end: t.end,
          litKind: 'int');
    }
    if (type == TokenType.DOUBLE) {
      return NormToken(
          exact: 'd:$lex',
          struct: '<double>',
          offset: t.offset,
          end: t.end,
          litKind: 'double');
    }
    if (type == TokenType.STRING) {
      return NormToken(
          exact: 's:$lex',
          struct: '<str>',
          offset: t.offset,
          end: t.end,
          litKind: 'String');
    }
    if (lex == 'true' || lex == 'false') {
      return NormToken(
          exact: 'b:$lex',
          struct: '<bool>',
          offset: t.offset,
          end: t.end,
          litKind: 'bool');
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
            isDecl: collector.declOffsets.contains(t.offset));
      }
      final bool callee = next?.lexeme == '(' || next?.lexeme == '<';
      final bool label = next?.lexeme == ':' && prev?.lexeme != '?';
      final String bare = lex.startsWith('_') ? lex.substring(1) : lex;
      final bool lower = bare.isNotEmpty &&
          bare[0].toLowerCase() == bare[0] &&
          bare[0].toUpperCase() != bare[0];
      final bool free = !afterDot &&
          !callee &&
          !label &&
          lower &&
          !_keepLower.contains(lex);
      return NormToken(
          exact: 'id:$lex',
          struct: free ? '<id>' : 'id:$lex',
          offset: t.offset,
          end: t.end,
          isFree: free);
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
    if (node.parent is FunctionDeclarationStatement) _decl(node.name);
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    skipOffsets.add(node.name.offset);
    super.visitMethodDeclaration(node);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    super.visitConstructorDeclaration(node);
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
  void visitFieldFormalParameter(FieldFormalParameter node) {
    super.visitFieldFormalParameter(node);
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
