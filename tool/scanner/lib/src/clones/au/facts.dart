/// Syntactic facts about one occurrence (control flow, async, privates, writes).
library;

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'source.dart';

const Set<String> _builtinTypes = <String>{
  'int',
  'double',
  'num',
  'bool',
  'dynamic',
  'void',
  'var',
  'String',
  'Object',
};

/// Facts gathered by one traversal of an occurrence.
class Facts extends RecursiveAstVisitor<void> {
  Facts(AstNode root) {
    _fnDepth = root is FunctionDeclaration ? -1 : 0;
    root.accept(this);
    privateUses.removeAll(declared);
  }

  int _fnDepth = 0;
  int _loopDepth = 0;
  int _switchDepth = 0;

  bool hasAwait = false;
  bool hasYield = false;
  bool escapes = false;
  int returns = 0;
  int tries = 0;
  bool usesThisSuper = false;
  final List<String> catchTypes = <String>[];
  final Set<String> declared = <String>{};
  final Set<String> assignedSimple = <String>{};
  final Set<String> privateUses = <String>{};
  final List<(int, String)> _calls = <(int, String)>[];
  List<String> get calls => (List<(int, String)>.of(
        _calls,
      )..sort((a, b) => a.$1.compareTo(b.$1)))
          .map((e) => e.$2)
          .toList();
  final List<String> strings = <String>[];

  @override
  void visitAwaitExpression(AwaitExpression node) {
    if (_fnDepth == 0) hasAwait = true;
    super.visitAwaitExpression(node);
  }

  @override
  void visitYieldStatement(YieldStatement node) {
    if (_fnDepth == 0) hasYield = true;
    super.visitYieldStatement(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    _fnDepth++;
    final l = _loopDepth, s = _switchDepth;
    _loopDepth = 0;
    _switchDepth = 0;
    super.visitFunctionExpression(node);
    _loopDepth = l;
    _switchDepth = s;
    _fnDepth--;
  }

  void _loop(void Function() f) {
    _loopDepth++;
    f();
    _loopDepth--;
  }

  @override
  void visitForStatement(ForStatement node) {
    if (node.awaitKeyword != null && _fnDepth == 0) hasAwait = true;
    _loop(() => super.visitForStatement(node));
  }

  @override
  void visitWhileStatement(WhileStatement node) =>
      _loop(() => super.visitWhileStatement(node));

  @override
  void visitDoStatement(DoStatement node) =>
      _loop(() => super.visitDoStatement(node));

  @override
  void visitSwitchStatement(SwitchStatement node) {
    _switchDepth++;
    super.visitSwitchStatement(node);
    _switchDepth--;
  }

  @override
  void visitBreakStatement(BreakStatement node) {
    if (_fnDepth == 0 && _loopDepth == 0 && _switchDepth == 0) escapes = true;
    super.visitBreakStatement(node);
  }

  @override
  void visitContinueStatement(ContinueStatement node) {
    if (_fnDepth == 0 && _loopDepth == 0) escapes = true;
    super.visitContinueStatement(node);
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    if (_fnDepth == 0) returns++;
    super.visitReturnStatement(node);
  }

  @override
  void visitTryStatement(TryStatement node) {
    tries++;
    for (final c in node.catchClauses) {
      catchTypes.add(
        c.exceptionType == null ? 'any' : normText(c.exceptionType!),
      );
    }
    super.visitTryStatement(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    declared.add(node.name.lexeme);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter node) {
    final n = node.name;
    if (n != null) declared.add(n.lexeme);
    super.visitSimpleFormalParameter(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    declared.add(node.name.lexeme);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitCatchClauseParameter(CatchClauseParameter node) {
    declared.add(node.name.lexeme);
    super.visitCatchClauseParameter(node);
  }

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement node) {
    declared.add(node.functionDeclaration.name.lexeme);
    super.visitFunctionDeclarationStatement(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final l = node.leftHandSide;
    if (l is SimpleIdentifier) assignedSimple.add(l.name);
    super.visitAssignmentExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    final o = node.operand;
    if (o is SimpleIdentifier &&
        (node.operator.lexeme == '++' || node.operator.lexeme == '--')) {
      assignedSimple.add(o.name);
    }
    super.visitPrefixExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    final o = node.operand;
    if (o is SimpleIdentifier &&
        (node.operator.lexeme == '++' || node.operator.lexeme == '--')) {
      assignedSimple.add(o.name);
    }
    super.visitPostfixExpression(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (node.name.length > 1 && node.name.startsWith('_')) {
      privateUses.add(node.name);
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitNamedType(NamedType node) {
    final n = node.name2.lexeme;
    if (n.length > 1 && n.startsWith('_')) privateUses.add(n);
    super.visitNamedType(node);
  }

  @override
  void visitThisExpression(ThisExpression node) {
    usesThisSuper = true;
    super.visitThisExpression(node);
  }

  @override
  void visitSuperExpression(SuperExpression node) {
    usesThisSuper = true;
    super.visitSuperExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    _calls.add((node.methodName.offset, node.methodName.name));
    super.visitMethodInvocation(node);
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    strings.add(node.value);
    super.visitSimpleStringLiteral(node);
  }
}

/// A plain variable reference (not a member / label / type name).
bool isVarRef(SimpleIdentifier id) {
  final n = id.name;
  if (n.isEmpty || _builtinTypes.contains(n)) return false;
  final c = n.codeUnitAt(0);
  if (c >= 65 && c <= 90) return false; // Types and CONSTANTS
  if (n.length > 1 &&
      n[0] == 'k' &&
      n.codeUnitAt(1) >= 65 &&
      n.codeUnitAt(1) <= 90) {
    return false; // kConstant
  }
  final p = id.parent;
  if (p is MethodInvocation && identical(p.methodName, id)) return false;
  if (p is PrefixedIdentifier && identical(p.identifier, id)) return false;
  if (p is PropertyAccess && identical(p.propertyName, id)) return false;
  if (p is Label || p is ConstructorName || p is CommentReference) return false;
  if (p is NamedExpression) return false;
  return true;
}

/// Variable references in [nodes] that are not declared inside them and whose
/// offset is not inside one of [excluded]; first-use order.
List<SimpleIdentifier> freeRefs(
  Iterable<AstNode> nodes,
  bool Function(int offset) excluded,
) {
  final all = <SimpleIdentifier>[];
  final declared = <String>{};
  for (final n in nodes) {
    final c = _Ids();
    n.accept(c);
    all.addAll(c.ids);
    declared.addAll(Facts(n).declared);
  }
  final seen = <String>{};
  final out = <SimpleIdentifier>[];
  for (final id in all) {
    if (excluded(id.offset) || !isVarRef(id) || declared.contains(id.name)) {
      continue;
    }
    if (seen.add(id.name)) out.add(id);
  }
  return out;
}

class _Ids extends RecursiveAstVisitor<void> {
  final List<SimpleIdentifier> ids = <SimpleIdentifier>[];
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) => ids.add(node);
}

/// Declared type text of variable [name] visible from [from] (parameters and
/// typed / literal-initialised locals), else null.
String? declaredTypeOf(String name, AstNode from) {
  String? fromParams(FormalParameterList? l) {
    if (l == null) return null;
    for (final p in l.parameters) {
      final inner = p is DefaultFormalParameter ? p.parameter : p;
      if (inner is SimpleFormalParameter && inner.name?.lexeme == name) {
        return inner.type == null
            ? null
            : normText(inner.type!).replaceAll(' ', '');
      }
    }
    return null;
  }

  AstNode? n = from;
  while (n != null) {
    String? t;
    if (n is FunctionDeclaration)
      t = fromParams(n.functionExpression.parameters);
    if (n is MethodDeclaration) t = fromParams(n.parameters);
    if (n is FunctionExpression) t = fromParams(n.parameters);
    if (t != null) return t;
    if (n is Block) {
      for (final s in n.statements) {
        if (s is VariableDeclarationStatement) {
          for (final v in s.variables.variables) {
            if (v.name.lexeme != name) continue;
            final ty = s.variables.type;
            if (ty != null) return normText(ty).replaceAll(' ', '');
            final init = v.initializer;
            if (init is IntegerLiteral) return 'int';
            if (init is DoubleLiteral) return 'double';
            if (init is SimpleStringLiteral) return 'String';
            if (init is BooleanLiteral) return 'bool';
          }
        }
      }
    }
    n = n.parent;
  }
  return null;
}

/// Name of the nearest enclosing class-like declaration, or null.
String? enclosingTypeName(AstNode n) {
  AstNode? p = n;
  while (p != null) {
    if (p is ClassDeclaration) return p.name.lexeme;
    if (p is MixinDeclaration) return p.name.lexeme;
    if (p is EnumDeclaration) return p.name.lexeme;
    if (p is ExtensionDeclaration) return p.name?.lexeme ?? 'extension';
    p = p.parent;
  }
  return null;
}
