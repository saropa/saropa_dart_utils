/// Shared AST helpers for the assurance layers (unresolved parsing).
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import '../normalize/normalize.dart';

/// A snippet wrapped as a function body so it parses standalone.
class WrappedSnippet {
  WrappedSnippet(
    this.text,
    this.prefixLen,
    this.isExpression,
    this.unit,
    this.hasErrors,
  );
  final String text;
  final int prefixLen;
  final bool isExpression;
  final CompilationUnit unit;
  final bool hasErrors;

  BlockFunctionBody get body =>
      (unit.declarations.first as FunctionDeclaration).functionExpression.body
          as BlockFunctionBody;
  List<Statement> get statements => body.block.statements;

  /// The expression when [isExpression].
  Expression? get expression {
    if (!isExpression || statements.isEmpty) return null;
    final Statement s = statements.first;
    return s is ExpressionStatement ? s.expression : null;
  }
}

const String snippetPrefix = 'Future<void> _w() async {\n';

/// Wraps [snippet] in an async function (so `await` parses) as statements.
WrappedSnippet wrapSnippet(String snippet) {
  final String t = snippet.trim();
  final bool stmt = t.endsWith(';') || t.endsWith('}');
  final String text = '$snippetPrefix${stmt ? t : '$t;'}\n}\n';
  final r = parseString(content: text, throwIfDiagnostics: false);
  final bool errs = r.errors.any(
    (e) => !const <String>{
      'break_outside_of_loop',
      'continue_outside_of_loop',
      'continue_label_invalid',
      'break_label_on_switch_member',
    }.contains(e.errorCode.name.toLowerCase()),
  );
  return WrappedSnippet(text, snippetPrefix.length, !stmt, r.unit, errs);
}

/// Source slice of [n] in a wrapped snippet.
String sliceOf(WrappedSnippet w, AstNode n) =>
    w.text.substring(n.offset, n.end);

/// Literal-ish atoms: safe to duplicate or reorder.
bool isLiteralOrIdent(Expression e) {
  if (e is ParenthesizedExpression) return isLiteralOrIdent(e.expression);
  return e is Literal &&
          e is! StringInterpolation &&
          e is! ListLiteral &&
          e is! SetOrMapLiteral ||
      e is SimpleIdentifier ||
      (e is ListLiteral && e.isConst && e.elements.isEmpty);
}

/// Syntactic side-effect freedom: no calls, assignments, increments, await,
/// non-const constructors, cascades or throws. Property reads are assumed
/// pure (getters can lie; that is an L3 'unknown', not decided here).
bool isPureExpression(Expression e) {
  final _PurityVisitor v = _PurityVisitor();
  e.accept(v);
  return v.pure;
}

class _PurityVisitor extends RecursiveAstVisitor<void> {
  bool pure = true;
  @override
  void visitMethodInvocation(MethodInvocation node) => pure = false;
  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) =>
      pure = false;
  @override
  void visitAssignmentExpression(AssignmentExpression node) => pure = false;
  @override
  void visitAwaitExpression(AwaitExpression node) => pure = false;
  @override
  void visitCascadeExpression(CascadeExpression node) => pure = false;
  @override
  void visitThrowExpression(ThrowExpression node) => pure = false;
  @override
  void visitRethrowExpression(RethrowExpression node) => pure = false;
  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (!node.isConst) pure = false;
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    if (node.operator.type == TokenType.PLUS_PLUS ||
        node.operator.type == TokenType.MINUS_MINUS)
      pure = false;
    super.visitPrefixExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    if (node.operator.type == TokenType.PLUS_PLUS ||
        node.operator.type == TokenType.MINUS_MINUS)
      pure = false;
    super.visitPostfixExpression(node);
  }
}

/// Positions of identifier [name] used as a *variable reference* (not a
/// member name, label or declaration) within [root].
class VarRefCollector extends RecursiveAstVisitor<void> {
  VarRefCollector(this.names);
  final Set<String> names;
  final List<SimpleIdentifier> refs = <SimpleIdentifier>[];

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (names.contains(node.name) && isVariableReference(node)) refs.add(node);
  }
}

/// True when [id] reads/writes a variable (not `x.id`, `id:` label, `id(...)`
/// method name, or a declaration).
bool isVariableReference(SimpleIdentifier id) {
  final AstNode? p = id.parent;
  if (p == null) return true;
  if (p is PrefixedIdentifier && p.identifier == id) return false;
  if (p is PropertyAccess && p.propertyName == id) return false;
  if (p is MethodInvocation && p.methodName == id) return false;
  if (p is Label) return false;
  if (p is VariableDeclaration &&
      p.name.lexeme == id.name &&
      p.name.offset == id.offset)
    return false;
  if (p is DeclaredIdentifier) return false;
  if (p is FormalParameter) return false;
  if (p is ConstructorFieldInitializer && p.fieldName == id) return false;
  if (p is NamedType) return false;
  return true;
}

/// Free identifier names used as variables in [e].
Set<String> identifiersIn(AstNode e) {
  final Set<String> out = <String>{};
  e.accept(_IdCollector(out));
  return out;
}

class _IdCollector extends RecursiveAstVisitor<void> {
  _IdCollector(this.out);
  final Set<String> out;
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (isVariableReference(node)) out.add(node.name);
  }
}

/// Names declared inside [n] (locals, closure params, loop vars, catch params).
Set<String> declaredNames(AstNode n) {
  final Set<String> out = <String>{};
  n.accept(_DeclCollector(out));
  return out;
}

class _DeclCollector extends RecursiveAstVisitor<void> {
  _DeclCollector(this.out);
  final Set<String> out;
  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    out.add(node.name.lexeme);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    out.add(node.name.lexeme);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter node) {
    final String? n = node.name?.lexeme;
    if (n != null) out.add(n);
    super.visitSimpleFormalParameter(node);
  }

  @override
  void visitCatchClause(CatchClause node) {
    final String? a = node.exceptionParameter?.name.lexeme;
    final String? b = node.stackTraceParameter?.name.lexeme;
    if (a != null) out.add(a);
    if (b != null) out.add(b);
    super.visitCatchClause(node);
  }
}

/// Canonical token strings for a snippet (identifiers/keywords from the
/// shared normaliser, literals from the raw slice so no literal is ever
/// abstracted). Null when the snippet does not parse.
List<String>? canonTokens(String snippet) {
  final WrappedSnippet w = wrapSnippet(snippet);
  if (w.hasErrors) return null;
  final NormalizedUnit u = normalizeSource(w.text);
  if (u.hasErrors) return null;
  final List<String> out = <String>[];
  final int bodyStart = w.prefixLen;
  final int bodyEnd = w.text.lastIndexOf('}');
  for (final CanonToken t in u.tokens) {
    if (t.offset < bodyStart || t.end > bodyEnd) continue;
    final String raw = w.text.substring(t.offset, t.end);
    final bool literal =
        raw.isNotEmpty &&
        (raw.codeUnitAt(0) == 0x22 ||
            raw.codeUnitAt(0) == 0x27 ||
            (raw.codeUnitAt(0) >= 0x30 && raw.codeUnitAt(0) <= 0x39) ||
            raw.startsWith('r\'') ||
            raw.startsWith('r"'));
    out.add(literal ? raw : t.text);
  }
  return out;
}
