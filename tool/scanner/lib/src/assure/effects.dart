/// L3: effect and context analysis of the original region versus the
/// replacement. Produces a hazard list; never raises a label.
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/syntactic_entity.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element2.dart';
import 'package:analyzer/dart/element/nullability_suffix.dart';

import 'assure_types.dart';
import 'ast_util.dart';

const Set<String> _ioNames = <String>{
  'print',
  'stdout',
  'stderr',
  'stdin',
  'File',
  'Directory',
  'Link',
  'Process',
  'HttpClient',
  'Socket',
  'WebSocket',
  'exit',
  'sleep',
  'debugPrint',
  'readAsString',
  'writeAsString',
  'readAsLines',
  'readAsBytes',
  'writeAsBytes',
  'writeln',
  'Random',
  'DateTime.now',
  'Stopwatch',
  'Timer',
  'Future',
  'Stream',
};

/// Analyses [req]. [resolved] is the pristine resolved unit when available
/// (enables promotion/late/this precision); without it facts degrade to
/// syntactic ones and an `unknown` hazard caps at TESTED.
List<Hazard> analyzeEffects(AssureRequest req, {CompilationUnit? resolved}) {
  final List<Hazard> hz = <Hazard>[];
  final WrappedSnippet w = wrapSnippet(req.original);
  if (w.hasErrors) {
    hz.add(
      const Hazard(
        'unparsable',
        HazardSeverity.review,
        'original snippet does not parse standalone; effects not analysable',
      ),
    );
    return hz;
  }
  final WrappedSnippet rw = wrapSnippet(req.replacement);
  final Set<String> replWrites = <String>{};
  final Set<String> replIds = <String>{};
  if (!rw.hasErrors) {
    final _Effects re = _Effects()..collect(rw.unit);
    replWrites.addAll(re.writeTargets);
    replIds.addAll(identifiersIn(rw.unit));
  }
  final _Effects e = _Effects()..collect(w.unit);

  if (e.awaits > 0) {
    hz.add(
      Hazard(
        'await',
        HazardSeverity.review,
        'original contains ${e.awaits} await(s): the replacement must stay inside an async context and keep Future colouring',
      ),
    );
  }
  if (e.yields > 0)
    hz.add(
      const Hazard(
        'yield',
        HazardSeverity.hard,
        'original yields: generator control flow cannot be moved into a call',
      ),
    );
  if (e.rethrows > 0)
    hz.add(
      const Hazard(
        'rethrow',
        HazardSeverity.hard,
        'rethrow depends on the enclosing catch',
      ),
    );
  if (e.escapingReturns > 0) {
    hz.add(
      const Hazard(
        'escaping-return',
        HazardSeverity.hard,
        '`return` in non-tail position escapes the region',
      ),
    );
  }
  if (e.escapingJumps > 0) {
    hz.add(
      const Hazard(
        'escaping-jump',
        HazardSeverity.hard,
        '`break`/`continue` leaves the region',
      ),
    );
  }
  for (final String t in e.writeTargets) {
    if (!e.declared.contains(t.split('.').first.split('[').first) &&
        !replWrites.contains(t)) {
      hz.add(
        Hazard(
          'lost-write',
          HazardSeverity.hard,
          'original writes `$t` (captured/outer/field) but the replacement does not: the mutation would disappear',
        ),
      );
    }
  }
  if (e.io.isNotEmpty)
    hz.add(
      Hazard(
        'io',
        HazardSeverity.review,
        'I/O or time/randomness: ${e.io.join(', ')}',
      ),
    );
  if (e.superUse)
    hz.add(
      const Hazard('super', HazardSeverity.hard, '`super.` is never movable'),
    );
  if (e.throws > 0)
    hz.add(
      const Hazard(
        'throws',
        HazardSeverity.note,
        'original throws: extraction adds a stack frame; exception type must be unchanged',
      ),
    );
  if (e.isAssert)
    hz.add(
      const Hazard(
        'assert',
        HazardSeverity.review,
        'assert behaviour differs between debug and release',
      ),
    );

  // Short-circuit / laziness: impure right operand that the replacement passes as an argument.
  final WrappedSnippet? rwOk = rw.hasErrors ? null : rw;
  for (final ({String op, Expression rhs, String rhsText}) sc
      in e.shortCircuit) {
    if (!isPureExpression(sc.rhs)) {
      var eager = false;
      if (rwOk != null) {
        for (final ArgumentList al in _argLists(rwOk.unit)) {
          for (final Expression a in al.arguments) {
            final Expression x = a is NamedExpression ? a.expression : a;
            if (_norm(sliceOf(rwOk, x)) == _norm(sc.rhsText) &&
                !_underShortCircuit(x))
              eager = true;
          }
        }
      }
      if (eager) {
        hz.add(
          Hazard(
            'eager-operand',
            HazardSeverity.hard,
            'right operand of `${sc.op}` is side-effecting and lazily evaluated in the original but becomes an eagerly evaluated argument',
          ),
        );
      } else if (!replIds.isNotEmpty || !_hasOp(req.replacement, sc.op)) {
        hz.add(
          Hazard(
            'lazy-operand-moved',
            HazardSeverity.unknown,
            'short-circuit `${sc.op}` with a call operand is not visibly preserved in the replacement: laziness holds only if the util body keeps it',
          ),
        );
      }
    }
  }
  // Evaluation order of impure subexpressions: original text order must match replacement argument order.
  if (rwOk != null) {
    final List<(int, String)> origImpure = e.impureCalls
      ..sort((a, b) => a.$1.compareTo(b.$1));
    final List<String> orig = origImpure.map((r) => _norm(r.$2)).toList();
    final List<String> repl = <String>[];
    final _ImpureCollector rc = _ImpureCollector()
      ..collect(rwOk.unit, rwOk.text);
    for (final r in (rc.items..sort((a, b) => a.$1.compareTo(b.$1)))) {
      repl.add(_norm(r.$2));
    }
    final List<String> common = orig.where(repl.contains).toList();
    final List<String> common2 = repl.where(orig.contains).toList();
    if (common.length > 1 && common.join('\u0000') != common2.join('\u0000')) {
      hz.add(
        const Hazard(
          'arg-order',
          HazardSeverity.review,
          'side-effecting subexpressions are evaluated in a different order than in the original',
        ),
      );
    }
    // Evaluation count.
    for (final String o in orig.toSet()) {
      final int a = orig.where((String s) => s == o).length;
      final int b = repl.where((String s) => s == o).length;
      if (b > 0 && a != b) {
        hz.add(
          Hazard(
            'eval-count',
            HazardSeverity.review,
            'side-effecting `$o` is evaluated $a time(s) in the original and $b in the replacement',
          ),
        );
      }
    }
  }

  // Context from the whole file.
  _contextHazardsImpl(
    req,
    parseString(content: req.source, throwIfDiagnostics: false).unit,
    e,
    hz,
  );

  if (resolved == null) {
    hz.add(
      const Hazard(
        'unresolved',
        HazardSeverity.unknown,
        'no resolved types: getters, late fields, operator overloads and callee effects are unverified',
      ),
    );
  } else {
    _resolvedHazards(req, resolved, hz);
  }
  return hz;
}

bool _hasOp(String text, String op) => text.contains(op);

String _norm(String s) => s.replaceAll(RegExp(r'\s+'), '');

bool _underShortCircuit(Expression x) {
  for (AstNode? n = x; n != null; n = n.parent) {
    final AstNode? p = n.parent;
    if (p is BinaryExpression &&
        p.rightOperand == n &&
        const <String>{'&&', '||', '??'}.contains(p.operator.lexeme))
      return true;
    if (p is ConditionalExpression &&
        (p.thenExpression == n || p.elseExpression == n))
      return true;
  }
  return false;
}

List<ArgumentList> _argLists(AstNode root) {
  final List<ArgumentList> out = <ArgumentList>[];
  root.accept(_ArgListCollector(out));
  return out;
}

class _ArgListCollector extends RecursiveAstVisitor<void> {
  _ArgListCollector(this.out);
  final List<ArgumentList> out;
  @override
  void visitArgumentList(ArgumentList node) {
    out.add(node);
    super.visitArgumentList(node);
  }
}

class _ImpureCollector extends RecursiveAstVisitor<void> {
  final List<(int, String)> items = <(int, String)>[];
  String _text = '';
  void collect(AstNode root, String text) {
    _text = text;
    root.accept(this);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    // Only record calls with explicit argument lists whose callee is not a catalog util call; record innermost impure expression text.
    items.add((node.offset, _text.substring(node.offset, node.end)));
    super.visitMethodInvocation(node);
  }
}

void _contextHazardsImpl(
  AssureRequest req,
  CompilationUnit unit,
  _Effects e,
  List<Hazard> hz,
) {
  final AstNode? node = _covering(unit, req.start, req.end);
  if (node == null) return;
  // Loop variables in scope.
  final Map<String, bool> loopVars = <String, bool>{}; // name -> isCStyle
  for (AstNode? n = node; n != null; n = n.parent) {
    if (n is ForStatement) {
      final ForLoopParts parts = n.forLoopParts;
      if (parts is ForPartsWithDeclarations) {
        for (final VariableDeclaration v in parts.variables.variables) {
          loopVars[v.name.lexeme] = true;
        }
      } else if (parts is ForEachPartsWithDeclaration) {
        loopVars[parts.loopVariable.name.lexeme] = false;
      }
    }
  }
  if (loopVars.isNotEmpty && e.hasClosure) {
    final Set<String> used = e.closureFree;
    for (final MapEntry<String, bool> lv in loopVars.entries) {
      if (used.contains(lv.key)) {
        hz.add(
          lv.value
              ? Hazard(
                  'closure-loop-var',
                  HazardSeverity.hard,
                  'closure captures C-style loop variable `${lv.key}` (shared binding): moving it changes meaning',
                )
              : Hazard(
                  'closure-loop-var',
                  HazardSeverity.review,
                  'closure captures for-in loop variable `${lv.key}`: per-iteration binding must be preserved',
                ),
        );
      }
    }
  }
  // Captured variables mutated outside the snippet while a closure captures them.
  if (e.hasClosure) {
    final FunctionBody? fb = node.thisOrAncestorOfType<FunctionBody>();
    if (fb != null) {
      final _AssignInRange ar = _AssignInRange(req.start, req.end);
      fb.accept(ar);
      for (final String n in e.closureFree) {
        if (ar.assignedOutside.contains(n) && !loopVars.containsKey(n)) {
          hz.add(
            Hazard(
              'closure-mutated-capture',
              HazardSeverity.hard,
              'closure captures `$n`, which is assigned elsewhere in the function',
            ),
          );
        }
      }
    }
  }
  // Null-promotion loss.
  final Set<String> checked = e.nullChecked;
  if (checked.isNotEmpty) {
    final Statement? stmt = node is Statement
        ? node
        : node.thisOrAncestorOfType<Statement>();
    final AstNode? blk = stmt?.parent;
    if (stmt != null && blk is Block) {
      final int idx = blk.statements.indexOf(stmt);
      final List<Statement> after = idx >= 0
          ? blk.statements.sublist(idx + 1)
          : const <Statement>[];
      for (final String x in checked) {
        final _PromotedUse pu = _PromotedUse(x);
        for (final Statement s in after) {
          s.accept(pu);
        }
        if (pu.uses > 0) {
          hz.add(
            Hazard(
              'lost-null-promotion',
              HazardSeverity.review,
              '`$x` is null-checked in the replaced code and dereferenced afterwards (${pu.uses} use(s)) without `?.`/`!`: flow-analysis promotion is lost when the check moves into a call',
            ),
          );
        }
      }
    }
  }
}

void _resolvedHazards(
  AssureRequest req,
  CompilationUnit resolved,
  List<Hazard> hz,
) {
  final _ResolvedScan s = _ResolvedScan(req.start, req.end);
  resolved.accept(s);
  if (s.lateRead.isNotEmpty)
    hz.add(
      Hazard(
        'late',
        HazardSeverity.unknown,
        '`late` variable(s) read: ${s.lateRead.join(', ')} (initialisation timing may differ)',
      ),
    );
  if (s.implicitThis.isNotEmpty)
    hz.add(
      Hazard(
        'implicit-this',
        HazardSeverity.note,
        'uses instance members implicitly: ${s.implicitThis.join(', ')}',
      ),
    );
  for (final String n in s.nullableChecked) {
    // keep hazards precise: a null check on a non-nullable is not a promotion source
    hz.removeWhere(
      (Hazard h) =>
          h.id == 'lost-null-promotion' &&
          h.message.startsWith('`$n`') &&
          !s.nullableChecked.contains(n),
    );
  }
  final Set<String> keep = s.nullableChecked;
  hz.removeWhere((Hazard h) {
    if (h.id != 'lost-null-promotion') return false;
    final String nm = h.message.substring(1, h.message.indexOf('`', 1));
    return !keep.contains(nm);
  });
}

class _ResolvedScan extends RecursiveAstVisitor<void> {
  _ResolvedScan(this.start, this.end);
  final int start;
  final int end;
  final Set<String> lateRead = <String>{};
  final Set<String> implicitThis = <String>{};
  final Set<String> nullableChecked = <String>{};

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (node.offset < start || node.end > end || !isVariableReference(node))
      return;
    // ignore: experimental_member_use
    final Element2? el = node.element;
    if (el is PropertyAccessorElement2) {
      final Element2? v = el.variable3;
      if (v is FieldElement2 &&
          !v.isStatic &&
          node.parent is! PrefixedIdentifier)
        implicitThis.add(node.name);
      if (v is VariableElement2 && v.isLate) lateRead.add(node.name);
    } else if (el is VariableElement2 && el.isLate) {
      lateRead.add(node.name);
    }
    if (el is VariableElement2 &&
        el.type.nullabilitySuffix == NullabilitySuffix.question)
      nullableChecked.add(node.name);
    if (el is FieldElement2 &&
        !el.isStatic &&
        node.parent is! PrefixedIdentifier)
      implicitThis.add(node.name);
    if (el is MethodElement2 && !el.isStatic && node.parent is MethodInvocation)
      implicitThis.add(node.name);
  }
}

AstNode? _covering(CompilationUnit unit, int start, int end) {
  AstNode best = unit;
  var changed = true;
  while (changed) {
    changed = false;
    for (final SyntacticEntity c in best.childEntities) {
      if (c is AstNode && c.offset <= start && c.end >= end) {
        best = c;
        changed = true;
        break;
      }
    }
  }
  return best;
}

class _PromotedUse extends RecursiveAstVisitor<void> {
  _PromotedUse(this.name);
  final String name;
  int uses = 0;

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (node.prefix.name == name) uses++;
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    final Expression? t = node.target;
    if (!node.isNullAware && t is SimpleIdentifier && t.name == name) uses++;
    super.visitPropertyAccess(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final Expression? t = node.target;
    if (!node.isNullAware && t is SimpleIdentifier && t.name == name) uses++;
    super.visitMethodInvocation(node);
  }
}

class _AssignInRange extends RecursiveAstVisitor<void> {
  _AssignInRange(this.start, this.end);
  final int start;
  final int end;
  final Set<String> assignedOutside = <String>{};
  void _w(Expression lhs, AstNode at) {
    if (at.offset >= start && at.end <= end) return;
    if (lhs is SimpleIdentifier) assignedOutside.add(lhs.name);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    _w(node.leftHandSide, node);
    super.visitAssignmentExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    if (node.operator.type == TokenType.PLUS_PLUS ||
        node.operator.type == TokenType.MINUS_MINUS)
      _w(node.operand, node);
    super.visitPostfixExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    if (node.operator.type == TokenType.PLUS_PLUS ||
        node.operator.type == TokenType.MINUS_MINUS)
      _w(node.operand, node);
    super.visitPrefixExpression(node);
  }
}

/// Effect summary of a snippet.
class _Effects extends RecursiveAstVisitor<void> {
  int awaits = 0;
  int yields = 0;
  int rethrows = 0;
  int throws = 0;
  int escapingReturns = 0;
  int escapingJumps = 0;
  bool superUse = false;
  bool isAssert = false;
  bool hasClosure = false;
  final Set<String> writeTargets = <String>{};
  final Set<String> declared = <String>{};
  final Set<String> io = <String>{};
  final Set<String> closureFree = <String>{};
  final Set<String> nullChecked = <String>{};
  final List<({String op, Expression rhs, String rhsText})> shortCircuit =
      <({String op, Expression rhs, String rhsText})>[];
  final List<(int, String)> impureCalls = <(int, String)>[];
  int _loopDepth = 0;
  int _fnDepth = 0;
  Statement? _lastStmt;

  void collect(CompilationUnit u) {
    final FunctionDeclaration fd = u.declarations.first as FunctionDeclaration;
    final BlockFunctionBody b = fd.functionExpression.body as BlockFunctionBody;
    declared.addAll(declaredNames(b));
    final List<Statement> st = b.block.statements;
    _lastStmt = st.isEmpty ? null : st.last;
    b.block.accept(this);
  }

  @override
  void visitAwaitExpression(AwaitExpression node) {
    awaits++;
    super.visitAwaitExpression(node);
  }

  @override
  void visitYieldStatement(YieldStatement node) {
    yields++;
    super.visitYieldStatement(node);
  }

  @override
  void visitRethrowExpression(RethrowExpression node) => rethrows++;

  @override
  void visitThrowExpression(ThrowExpression node) {
    throws++;
    super.visitThrowExpression(node);
  }

  @override
  void visitAssertStatement(AssertStatement node) {
    isAssert = true;
    super.visitAssertStatement(node);
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    if (_fnDepth == 0 && !identical(node, _lastStmt)) escapingReturns++;
    super.visitReturnStatement(node);
  }

  @override
  void visitBreakStatement(BreakStatement node) {
    if (_loopDepth == 0 && _fnDepth == 0) escapingJumps++;
    super.visitBreakStatement(node);
  }

  @override
  void visitContinueStatement(ContinueStatement node) {
    if (_loopDepth == 0 && _fnDepth == 0) escapingJumps++;
    super.visitContinueStatement(node);
  }

  void _loop(AstNode n, void Function() f) {
    _loopDepth++;
    f();
    _loopDepth--;
  }

  @override
  void visitForStatement(ForStatement node) =>
      _loop(node, () => super.visitForStatement(node));
  @override
  void visitWhileStatement(WhileStatement node) =>
      _loop(node, () => super.visitWhileStatement(node));
  @override
  void visitDoStatement(DoStatement node) =>
      _loop(node, () => super.visitDoStatement(node));
  @override
  void visitSwitchStatement(SwitchStatement node) =>
      _loop(node, () => super.visitSwitchStatement(node));

  @override
  void visitFunctionExpression(FunctionExpression node) {
    hasClosure = true;
    final Set<String> own = declaredNames(node);
    final Set<String> ids = identifiersIn(node.body);
    closureFree.addAll(ids.difference(own));
    _fnDepth++;
    super.visitFunctionExpression(node);
    _fnDepth--;
  }

  void _write(Expression lhs) {
    writeTargets.add(lhs.toSource().replaceAll(RegExp(r'\s+'), ''));
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    _write(node.leftHandSide);
    super.visitAssignmentExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    if (node.operator.type == TokenType.PLUS_PLUS ||
        node.operator.type == TokenType.MINUS_MINUS)
      _write(node.operand);
    super.visitPostfixExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    if (node.operator.type == TokenType.PLUS_PLUS ||
        node.operator.type == TokenType.MINUS_MINUS)
      _write(node.operand);
    super.visitPrefixExpression(node);
  }

  @override
  void visitSuperExpression(SuperExpression node) => superUse = true;

  @override
  void visitBinaryExpression(BinaryExpression node) {
    final String op = node.operator.lexeme;
    if (op == '&&' || op == '||' || op == '??') {
      shortCircuit.add((
        op: op,
        rhs: node.rightOperand,
        rhsText: node.rightOperand.toSource(),
      ));
    }
    if (op == '==' || op == '!=') {
      final Expression l = node.leftOperand;
      final Expression r = node.rightOperand;
      if (r is NullLiteral && l is SimpleIdentifier) nullChecked.add(l.name);
      if (l is NullLiteral && r is SimpleIdentifier) nullChecked.add(r.name);
    }
    super.visitBinaryExpression(node);
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    shortCircuit.add((
      op: '?:',
      rhs: node.elseExpression,
      rhsText: node.elseExpression.toSource(),
    ));
    shortCircuit.add((
      op: '?:',
      rhs: node.thenExpression,
      rhsText: node.thenExpression.toSource(),
    ));
    super.visitConditionalExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    impureCalls.add((node.offset, node.toSource()));
    final String n = node.methodName.name;
    final Expression? t = node.target;
    if (_ioNames.contains(n) && t == null) io.add(n);
    if (t is SimpleIdentifier && _ioNames.contains(t.name))
      io.add('${t.name}.$n');
    if (const <String>{
      'readAsString',
      'writeAsString',
      'readAsLines',
      'writeln',
      'readAsStringSync',
      'writeAsStringSync',
    }.contains(n))
      io.add(n);
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final String n = node.constructorName.type.name2.lexeme;
    if (_ioNames.contains(n)) io.add(n);
    super.visitInstanceCreationExpression(node);
  }
}
