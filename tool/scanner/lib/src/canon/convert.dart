/// Analyzer AST -> canonicalisation IR (see ir.dart for the node layout).
///
/// Structural normalisation done here (CL1+, not rules): redundant
/// parentheses are dropped (the printer re-inserts them by precedence),
/// single-statement bodies get braces, expression bodies become
/// `{ return e; }` (`{ e; }` for void), type annotations, `final`/`var`/
/// `late`, `new`, `this.` and trailing commas are dropped.
// ignore_for_file: avoid_renaming_method_parameters
library;

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'ir.dart';

/// Declared type of a local / parameter.
class Ty {
  const Ty(this.base, {this.nullable = false});
  final String base;
  final bool nullable;

  /// Parses `List<int>?` style source text.
  static Ty parse(String src) {
    var s = src.trim();
    final nullable = s.endsWith('?');
    if (nullable) s = s.substring(0, s.length - 1);
    final lt = s.indexOf('<');
    if (lt > 0) s = s.substring(0, lt);
    return Ty(s, nullable: nullable);
  }

  @override
  String toString() => nullable ? '$base?' : base;
}

/// Facts collected from one member before conversion.
class MemberInfo {
  final Set<String> locals = <String>{};
  final Set<int> declOffsets = <int>{};
  final Map<String, Ty> declTypes = <String, Ty>{};
}

class _InfoCollector extends RecursiveAstVisitor<void> {
  _InfoCollector(this.info);
  final MemberInfo info;

  void _decl(Token name, TypeAnnotation? type, {Expression? init}) {
    info.locals.add(name.lexeme);
    info.declOffsets.add(name.offset);
    if (type != null) {
      info.declTypes[name.lexeme] = Ty.parse(type.toSource());
    } else if (init != null) {
      final t = _literalType(init);
      if (t != null) info.declTypes[name.lexeme] = t;
    }
  }

  @override
  void visitVariableDeclarationList(VariableDeclarationList node) {
    for (final v in node.variables) {
      _decl(v.name, node.type, init: v.initializer);
    }
    super.visitVariableDeclarationList(node);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter node) {
    final n = node.name;
    if (n != null) _decl(n, node.type);
    super.visitSimpleFormalParameter(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    _decl(node.name, node.type);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitCatchClauseParameter(CatchClauseParameter node) {
    _decl(node.name, null);
    super.visitCatchClauseParameter(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (node.parent is FunctionDeclarationStatement) {
      info.locals.add(node.name.lexeme);
      info.declOffsets.add(node.name.offset);
    }
    super.visitFunctionDeclaration(node);
  }
}

Ty? _literalType(Expression e) {
  if (e is IntegerLiteral) return const Ty('int');
  if (e is DoubleLiteral) return const Ty('double');
  if (e is BooleanLiteral) return const Ty('bool');
  if (e is StringLiteral) return const Ty('String');
  if (e is ListLiteral) return const Ty('List');
  return null;
}

/// Collects [MemberInfo] for [member].
MemberInfo collectInfo(AstNode member) {
  final i = MemberInfo();
  member.accept(_InfoCollector(i));
  return i;
}

/// Converts one member (function / method / constructor).
class Converter extends GeneralizingAstVisitor<N> {
  Converter(
    this.info, {
    this.includeMetadata = false,
    this.keepReturnType = false,
  });
  final MemberInfo info;
  final bool includeMetadata;

  /// Keep function / method return types in the stream (what the clone
  /// normalizer does); normalizeSource drops them.
  final bool keepReturnType;
  bool _voidReturn = false;

  N convMember(AstNode member) => _generic(member, root: true);

  // ------------------------------------------------------------ helpers
  PTok _pt(
    Token t, {
    bool decl = false,
    bool label = false,
    bool member = false,
  }) {
    final type = t.type;
    var kind = kPunct;
    var isDecl = decl;
    if (type == TokenType.IDENTIFIER) {
      kind = kIdent;
      isDecl = decl || info.declOffsets.contains(t.offset);
    } else if (type == TokenType.INT || type == TokenType.HEXADECIMAL) {
      kind = kInt;
    } else if (type == TokenType.DOUBLE) {
      kind = kDouble;
    } else if (type == TokenType.STRING) {
      kind = kStr;
    }
    return PTok(
      t.lexeme,
      kind,
      t.offset,
      t.end,
      decl: isDecl,
      label: label,
      member: member,
    );
  }

  N _tok(
    Token t, {
    bool decl = false,
    bool label = false,
    bool member = false,
  }) =>
      N(
        'tok',
        t: _pt(t, decl: decl, label: label, member: member),
        off: t.offset,
        end: t.end,
      );

  N _lit(Token t, String ty) =>
      N('lit', s: t.lexeme, ty: ty, off: t.offset, end: t.end);

  N _none(AstNode at) => N('none', off: at.offset, end: at.end);

  /// Expression conversion with paren stripping.
  N cx(Expression e) => u(conv(e));

  List<PTok> _typeArgs(TypeArgumentList? l) {
    if (l == null) return const <PTok>[];
    final out = <PTok>[];
    for (Token? t = l.beginToken;; t = t.next) {
      if (t == null) break;
      out.add(_pt(t));
      if (identical(t, l.endToken)) break;
    }
    return out;
  }

  N _block(Statement s) {
    final c = conv(s);
    if (c.k == 'block') return c;
    return N('block', kids: <N>[c], off: s.offset, end: s.end);
  }

  // ------------------------------------------------------------ dispatch
  N conv(AstNode n) => n.accept(this)!;

  @override
  N visitNode(AstNode node) => _generic(node);

  @override
  N visitParenthesizedExpression(ParenthesizedExpression n) =>
      N('paren', kids: <N>[conv(n.expression)], off: n.offset, end: n.end);

  @override
  N visitBinaryExpression(BinaryExpression n) => N(
        'bin',
        s: n.operator.lexeme,
        kids: <N>[cx(n.leftOperand), cx(n.rightOperand)],
        off: n.offset,
        end: n.end,
      );

  @override
  N visitPrefixExpression(PrefixExpression n) {
    final op = n.operator.lexeme;
    return N(
      op == '!' ? 'not' : 'un',
      s: op == '!' ? '' : op,
      kids: <N>[cx(n.operand)],
      off: n.offset,
      end: n.end,
    );
  }

  @override
  N visitPostfixExpression(PostfixExpression n) => N(
        'post',
        s: n.operator.lexeme,
        kids: <N>[cx(n.operand)],
        off: n.offset,
        end: n.end,
      );

  @override
  N visitAwaitExpression(AwaitExpression n) => N(
        'un',
        s: 'await',
        kids: <N>[cx(n.expression)],
        off: n.offset,
        end: n.end,
      );

  @override
  N visitThrowExpression(ThrowExpression n) =>
      N('throw', kids: <N>[cx(n.expression)], off: n.offset, end: n.end);

  @override
  N visitConditionalExpression(ConditionalExpression n) => N(
        'cond',
        kids: <N>[cx(n.condition), cx(n.thenExpression), cx(n.elseExpression)],
        off: n.offset,
        end: n.end,
      );

  @override
  N visitAssignmentExpression(AssignmentExpression n) => N(
        'assign',
        s: n.operator.lexeme,
        kids: <N>[cx(n.leftHandSide), cx(n.rightHandSide)],
        off: n.offset,
        end: n.end,
      );

  @override
  N visitAsExpression(AsExpression n) => N(
        'bin',
        s: 'as',
        kids: <N>[cx(n.expression), _generic(n.type)],
        off: n.offset,
        end: n.end,
      );

  @override
  N visitIsExpression(IsExpression n) => N(
        'bin',
        s: n.notOperator == null ? 'is' : 'is!',
        kids: <N>[cx(n.expression), _generic(n.type)],
        off: n.offset,
        end: n.end,
      );

  @override
  N visitSimpleIdentifier(SimpleIdentifier n) => N(
        'id',
        s: n.name,
        ty: info.locals.contains(n.name) ? 'L' : '',
        off: n.offset,
        end: n.end,
      );

  @override
  N visitIntegerLiteral(IntegerLiteral n) => _lit(n.literal, 'int');

  @override
  N visitDoubleLiteral(DoubleLiteral n) => _lit(n.literal, 'double');

  @override
  N visitBooleanLiteral(BooleanLiteral n) => _lit(n.literal, 'bool');

  @override
  N visitNullLiteral(NullLiteral n) => _lit(n.literal, 'null');

  @override
  N visitSimpleStringLiteral(SimpleStringLiteral n) =>
      _lit(n.literal, 'String');

  @override
  N visitPrefixedIdentifier(PrefixedIdentifier n) => N(
        'prop',
        s: '.',
        kids: <N>[conv(n.prefix), _tok(n.identifier.token)],
        off: n.offset,
        end: n.end,
      );

  @override
  N visitPropertyAccess(PropertyAccess n) {
    final tg = n.target;
    final op = n.operator.lexeme;
    if (tg == null) {
      return N(
        'prop',
        s: op,
        kids: <N>[_none(n), _tok(n.propertyName.token)],
        off: n.offset,
        end: n.end,
      );
    }
    if (tg is ThisExpression && op == '.') {
      return N(
        'id',
        s: n.propertyName.name,
        ty: info.locals.contains(n.propertyName.name) ? 'L' : '',
        off: n.offset,
        end: n.end,
      );
    }
    return N(
      'prop',
      s: op,
      kids: <N>[cx(tg), _tok(n.propertyName.token)],
      off: n.offset,
      end: n.end,
    );
  }

  @override
  N visitMethodInvocation(MethodInvocation n) {
    final tg = n.target;
    final op = n.operator?.lexeme ?? '';
    final args = N(
      'args',
      kids: <N>[for (final a in n.argumentList.arguments) _arg(a)],
      off: n.argumentList.offset,
      end: n.end,
    );
    final N target =
        (tg == null || (tg is ThisExpression && op == '.')) ? _none(n) : cx(tg);
    final s = target.k == 'none' && op == '.' ? '' : op;
    return N(
      'inv',
      s: s,
      kids: <N>[target, _tok(n.methodName.token), args],
      ta: _typeArgs(n.typeArguments),
      off: n.offset,
      end: n.end,
    );
  }

  @override
  N visitListLiteral(ListLiteral n) => N(
        'list',
        s: n.constKeyword != null ? 'const' : '',
        kids: <N>[for (final e in n.elements) conv(e)],
        ta: _typeArgs(n.typeArguments),
        off: n.offset,
        end: n.end,
      );

  @override
  N visitSpreadElement(SpreadElement n) => N(
        'spread',
        s: n.spreadOperator.lexeme,
        kids: <N>[cx(n.expression)],
        off: n.offset,
        end: n.end,
      );

  @override
  N visitForElement(ForElement n) {
    final p = n.forLoopParts;
    if (p is ForEachPartsWithDeclaration && n.awaitKeyword == null) {
      return N(
        'efor',
        kids: <N>[
          _tok(p.loopVariable.name, decl: true),
          cx(p.iterable),
          conv(n.body),
        ],
        off: n.offset,
        end: n.end,
      );
    }
    return _generic(n);
  }

  @override
  N visitIfElement(IfElement n) {
    if (n.caseClause != null) return _generic(n);
    return N(
      'eif',
      kids: <N>[
        cx(n.expression),
        conv(n.thenElement),
        if (n.elseElement != null) conv(n.elseElement!),
      ],
      off: n.offset,
      end: n.end,
    );
  }

  @override
  N visitFunctionExpression(FunctionExpression n) =>
      n.parent is FunctionDeclaration ? _generic(n) : _lambda(n);

  @override
  N visitFormalParameterList(FormalParameterList n) => _params(n);

  @override
  N visitBlockFunctionBody(BlockFunctionBody n) => N(
        'seq',
        kids: <N>[..._bodyKw(n.keyword, n.star), conv(n.block)],
        off: n.offset,
        end: n.end,
      );

  @override
  N visitExpressionFunctionBody(ExpressionFunctionBody n) {
    final e = cx(n.expression);
    final st = _voidReturn
        ? N('expr', kids: <N>[e], off: n.offset, end: n.end)
        : N('ret', kids: <N>[e], off: n.offset, end: n.end);
    return N(
      'seq',
      kids: <N>[
        ..._bodyKw(n.keyword, null),
        N('block', kids: <N>[st], off: n.offset, end: n.end),
      ],
      off: n.offset,
      end: n.end,
    );
  }

  @override
  N visitBlock(Block n) => N(
        'block',
        kids: <N>[for (final s in n.statements) conv(s)],
        off: n.offset,
        end: n.end,
      );

  @override
  N visitExpressionStatement(ExpressionStatement n) =>
      N('expr', kids: <N>[cx(n.expression)], off: n.offset, end: n.end);

  @override
  N visitReturnStatement(ReturnStatement n) {
    final e = n.expression;
    return N('ret', kids: <N>[if (e != null) cx(e)], off: n.offset, end: n.end);
  }

  @override
  N visitBreakStatement(BreakStatement n) => N(
        'jump',
        s: 'break',
        kids: <N>[if (n.label != null) _tok(n.label!.token, label: true)],
        off: n.offset,
        end: n.end,
      );

  @override
  N visitContinueStatement(ContinueStatement n) => N(
        'jump',
        s: 'continue',
        kids: <N>[if (n.label != null) _tok(n.label!.token, label: true)],
        off: n.offset,
        end: n.end,
      );

  @override
  N visitVariableDeclarationStatement(VariableDeclarationStatement n) {
    final l = n.variables;
    if (l.variables.length == 1) {
      final v = l.variables.first;
      final s = l.isConst ? 'const' : (l.isLate ? 'late' : '');
      return N(
        'decl',
        s: s,
        kids: <N>[
          _tok(v.name, decl: true),
          if (v.initializer != null) cx(v.initializer!),
        ],
        off: n.offset,
        end: n.end,
      );
    }
    return _generic(n);
  }

  @override
  N visitIfStatement(IfStatement n) {
    if (n.caseClause != null) return _generic(n);
    final e = n.elseStatement;
    return N(
      'if',
      kids: <N>[
        cx(n.expression),
        _block(n.thenStatement),
        if (e != null) (e is IfStatement ? conv(e) : _block(e)),
      ],
      off: n.offset,
      end: n.end,
    );
  }

  @override
  N visitForStatement(ForStatement n) {
    final p = n.forLoopParts;
    if (p is ForEachPartsWithDeclaration) {
      return N(
        'foreach',
        s: n.awaitKeyword != null ? 'await' : '',
        kids: <N>[
          _tok(p.loopVariable.name, decl: true),
          cx(p.iterable),
          _block(n.body),
        ],
        off: n.offset,
        end: n.end,
      );
    }
    return _generic(n);
  }

  @override
  N visitTryStatement(TryStatement n) {
    final g = _generic(n);
    return N('try', kids: g.kids, off: n.offset, end: n.end);
  }

  @override
  N visitLabel(Label n) => N(
        'seq',
        kids: <N>[_tok(n.label.token, label: true), _tok(n.colon)],
        off: n.offset,
        end: n.end,
      );

  @override
  N visitNamedExpression(NamedExpression n) => _arg(n);

  @override
  N visitCascadeExpression(CascadeExpression n) {
    final g = _generic(n);
    return N('seq', s: 'cascade', kids: g.kids, off: n.offset, end: n.end);
  }

  N _arg(Expression a) => a is NamedExpression
      ? N(
          'named',
          s: a.name.label.name,
          kids: <N>[cx(a.expression)],
          off: a.offset,
          end: a.end,
        )
      : cx(a);

  List<N> _bodyKw(Token? kw, Token? star) => <N>[
        if (kw != null) _tok(kw),
        if (star != null) _tok(star),
      ];

  N _params(FormalParameterList l) {
    final simple = l.parameters.every(
      (p) =>
          p is SimpleFormalParameter &&
          p.isRequiredPositional &&
          p.name != null &&
          p.metadata.isEmpty &&
          p.covariantKeyword == null,
    );
    if (!simple) return _generic(l);
    return N(
      'params',
      kids: <N>[
        for (final p in l.parameters)
          N(
            'param',
            s: (p as SimpleFormalParameter).name!.lexeme,
            t: _pt(p.name!, decl: true),
            off: p.offset,
            end: p.end,
          ),
      ],
      off: l.offset,
      end: l.end,
    );
  }

  N _lambda(FunctionExpression f) {
    final body = f.body;
    final params = f.parameters == null
        ? N('params', off: f.offset, end: f.end)
        : conv(f.parameters!);
    final isAsync = body.keyword?.lexeme == 'async' || body.star != null;
    final N b;
    if (body is ExpressionFunctionBody) {
      b = cx(body.expression);
    } else if (body is BlockFunctionBody) {
      b = conv(body.block);
    } else {
      b = _generic(body);
    }
    // async* / sync* lambdas stay opaque (star carried in the key).
    return N(
      'fn',
      s: isAsync
          ? 'async${body.star?.lexeme ?? ''}'
          : (body.star != null ? 'sync*' : ''),
      kids: <N>[params, b],
      off: f.offset,
      end: f.end,
    );
  }

  bool _isSkippedType(AstNode node, AstNode parent) {
    if (node is! TypeAnnotation) return false;
    if (keepReturnType &&
        (parent is MethodDeclaration || parent is FunctionDeclaration))
      return false;
    return parent is VariableDeclarationList ||
        parent is SimpleFormalParameter ||
        parent is DeclaredIdentifier ||
        parent is MethodDeclaration ||
        parent is FunctionDeclaration ||
        parent is CatchClause;
  }

  N _generic(AstNode node, {bool root = false}) {
    final kids = <N>[];
    final parent = node;
    final isStmt = node is Statement;
    final wrapBody = parent is WhileStatement ||
        parent is ForStatement ||
        parent is DoStatement ||
        parent is LabeledStatement;
    if (root) {
      final rt = node is FunctionDeclaration
          ? node.returnType
          : (node is MethodDeclaration ? node.returnType : null);
      _voidReturn = rt != null && rt.toSource() == 'void';
    }
    for (final e in node.childEntities) {
      if (e is Token) {
        final t = e;
        final lx = t.lexeme;
        if (t.type.isKeyword &&
            (lx == 'final' || lx == 'var' || lx == 'late' || lx == 'new'))
          continue;
        if (lx == 'this' && t.next?.type == TokenType.PERIOD) continue;
        if (lx == '.' && t.previous?.lexeme == 'this') continue;
        if (lx == ',') {
          final nx = t.next;
          if (nx != null &&
              (nx.type == TokenType.CLOSE_PAREN ||
                  nx.type == TokenType.CLOSE_SQUARE_BRACKET ||
                  nx.type == TokenType.CLOSE_CURLY_BRACKET)) {
            continue;
          }
        }
        var member = false;
        if (root &&
            (node is FunctionDeclaration && t == node.name ||
                node is MethodDeclaration && t == node.name)) {
          member = true;
        }
        kids.add(_tok(t, member: member));
      } else if (e is AstNode) {
        if (e is Comment) continue;
        if (e is Annotation) {
          if (includeMetadata) kids.add(_generic(e));
          continue;
        }
        if (_isSkippedType(e, parent)) continue;
        if (wrapBody && e is Statement && e is! Block) {
          kids.add(N('block', kids: <N>[conv(e)], off: e.offset, end: e.end));
          continue;
        }
        kids.add(conv(e));
      }
    }
    return N(
      'seq',
      s: isStmt ? 'stmt' : '',
      kids: kids,
      off: node.offset,
      end: node.end,
    );
  }
}
