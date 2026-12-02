/// L1: inline the util body at the call site with bound arguments, canonicalise
/// both sides with the shared normaliser and compare.
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'assure_types.dart';
import 'ast_util.dart';

/// Parsed util (function, method, or getter).
class UtilSig {
  UtilSig({
    required this.name,
    required this.params,
    required this.bodyText,
    required this.bodyIsExpression,
    required this.isMember,
    required this.isGetter,
    required this.isAsync,
    required this.hasMultiStatementBody,
    required this.bodyNode,
    required this.bodySource,
  });
  final String name;
  final List<UtilParam> params;

  /// Expression text of the body (`return e;` / `=> e` unwrapped); empty when none.
  final String bodyText;
  final bool bodyIsExpression;

  /// Extension/class member (has a receiver) vs top-level function.
  final bool isMember;
  final bool isGetter;
  final bool isAsync;
  final bool hasMultiStatementBody;
  final Expression? bodyNode;
  final String bodySource;
}

class UtilParam {
  UtilParam(
    this.name, {
    required this.isNamed,
    required this.isRequired,
    this.defaultText,
    this.type,
  });
  final String name;
  final bool isNamed;
  final bool isRequired;
  final String? defaultText;
  final String? type;
}

/// Parses [source] as a function / member / getter; null if unrecognised.
UtilSig? parseUtil(String source) {
  for (final String text in <String>[
    source,
    'extension _W on Object {\n$source\n}\n',
  ]) {
    final r = parseString(content: text, throwIfDiagnostics: false);
    if (r.errors.isNotEmpty) continue;
    for (final CompilationUnitMember d in r.unit.declarations) {
      if (d is FunctionDeclaration)
        return _fromFn(
          text,
          d.name.lexeme,
          d.functionExpression.parameters,
          d.functionExpression.body,
          d.isGetter,
          false,
        );
      if (d is ExtensionDeclaration ||
          d is ClassDeclaration ||
          d is MixinDeclaration) {
        final List<ClassMember> ms = d is ExtensionDeclaration
            ? d.members
            : d is ClassDeclaration
            ? d.members
            : (d as MixinDeclaration).members;
        for (final ClassMember m in ms) {
          if (m is MethodDeclaration)
            return _fromFn(
              text,
              m.name.lexeme,
              m.parameters,
              m.body,
              m.isGetter,
              !m.isStatic,
            );
        }
      }
    }
  }
  return null;
}

UtilSig _fromFn(
  String text,
  String name,
  FormalParameterList? ps,
  FunctionBody body,
  bool getter,
  bool member,
) {
  final List<UtilParam> params = <UtilParam>[];
  for (final FormalParameter p in ps?.parameters ?? const <FormalParameter>[]) {
    final FormalParameter core = p is DefaultFormalParameter ? p.parameter : p;
    final String? n = core.name?.lexeme;
    if (n == null) continue;
    params.add(
      UtilParam(
        n,
        isNamed: p.isNamed,
        isRequired: p.isRequired,
        defaultText: p is DefaultFormalParameter
            ? p.defaultValue?.toSource()
            : null,
        type: core is SimpleFormalParameter ? core.type?.toSource() : null,
      ),
    );
  }
  Expression? expr;
  var multi = false;
  if (body is ExpressionFunctionBody) {
    expr = body.expression;
  } else if (body is BlockFunctionBody) {
    final List<Statement> st = body.block.statements;
    if (st.length == 1 &&
        st.first is ReturnStatement &&
        (st.first as ReturnStatement).expression != null) {
      expr = (st.first as ReturnStatement).expression;
    } else {
      multi = true;
    }
  }
  return UtilSig(
    name: name,
    params: params,
    bodyText: expr == null ? '' : text.substring(expr.offset, expr.end),
    bodyIsExpression: expr != null,
    isMember: member,
    isGetter: getter,
    isAsync: body.isAsynchronous,
    hasMultiStatementBody: multi,
    bodyNode: expr,
    bodySource: text,
  );
}

/// L1 verdict.
class RoundTrip {
  RoundTrip(
    this.result,
    this.hazards, {
    this.inlined,
    this.rules = const <String>[],
    this.tempBound = const <String>[],
  });
  final LayerResult result;
  final List<Hazard> hazards;
  final String? inlined;
  final List<String> rules;
  final List<String> tempBound;
}

class _Edit {
  _Edit(this.start, this.end, this.text);
  final int start;
  final int end;
  final String text;
}

bool _atomic(Expression e) =>
    e is SimpleIdentifier ||
    e is Literal && e is! StringInterpolation ||
    e is ParenthesizedExpression ||
    e is PrefixedIdentifier ||
    e is PropertyAccess ||
    e is MethodInvocation ||
    e is IndexExpression;

String _paren(Expression e, String text) => _atomic(e) ? text : '($text)';

bool _isLazyPosition(AstNode use, AstNode root) {
  for (AstNode? n = use; n != null && n != root; n = n.parent) {
    final AstNode? p = n.parent;
    if (p is BinaryExpression && p.rightOperand == n) {
      final String op = p.operator.lexeme;
      if (op == '&&' || op == '||' || op == '??') return true;
    }
    if (p is ConditionalExpression &&
        (p.thenExpression == n || p.elseExpression == n))
      return true;
    if (p is FunctionExpression) return true;
    if (p is AssignmentExpression &&
        p.rightHandSide == n &&
        p.operator.lexeme == '??=')
      return true;
    if (p is MethodInvocation && p.isNullAware && p.argumentList == n)
      return true;
  }
  return false;
}

/// Runs the round trip for [req] using [util].
RoundTrip roundTrip(AssureRequest req, UtilSig util) {
  final List<Hazard> hz = <Hazard>[];
  LayerResult res(
    LayerStatus s,
    AssuranceLabel cap,
    String reason, [
    List<String> d = const <String>[],
  ]) =>
      LayerResult(layer: 'L1', status: s, cap: cap, reason: reason, details: d);
  RoundTrip inconclusive(String why) =>
      RoundTrip(res(LayerStatus.inconclusive, AssuranceLabel.review, why), hz);

  if (!util.bodyIsExpression) {
    return inconclusive(
      util.hasMultiStatementBody
          ? 'util has a multi-statement body: statement splicing is not proven here'
          : 'util has no body',
    );
  }
  // Replacement wrapped for parsing.
  final WrappedSnippet rw = wrapSnippet(req.replacement);
  if (rw.hasErrors) return inconclusive('replacement does not parse');
  final AstNode? rootNode = rw.isExpression
      ? rw.expression
      : (rw.statements.length == 1 ? rw.statements.first : null);
  if (rootNode == null)
    return inconclusive('replacement is not a single expression/statement');

  // Find the call to the util.
  final _CallFinder finder = _CallFinder(util.name, util.isGetter);
  rootNode.accept(finder);
  if (finder.found == null)
    return inconclusive('no call of `${util.name}` found in the replacement');
  final AstNode call = finder.found!;

  Expression? receiver;
  List<Expression> positional = <Expression>[];
  final Map<String, Expression> named = <String, Expression>{};
  ArgumentList? al;
  final bool member =
      req.utilIsMember ??
      (util.isMember ||
          (util.isGetter &&
              (call is PropertyAccess || call is PrefixedIdentifier)) ||
          util.bodySource.contains('this'));
  if (call is MethodInvocation) {
    receiver = member ? call.target : null;
    al = call.argumentList;
  } else if (call is PropertyAccess) {
    receiver = call.target;
  } else if (call is PrefixedIdentifier) {
    receiver = call.prefix;
  } else if (call is FunctionExpressionInvocation) {
    al = call.argumentList;
  }
  if (member && receiver == null)
    return inconclusive(
      'member util called without a receiver (implicit this)',
    );
  for (final Expression a in al?.arguments ?? const <Expression>[]) {
    if (a is NamedExpression) {
      named[a.name.label.name] = a.expression;
    } else {
      positional.add(a);
    }
  }
  // Bind formals.
  final Map<String, String> bind = <String, String>{};
  final Map<String, Expression?> bindExpr = <String, Expression?>{};
  var pi = 0;
  for (final UtilParam p in util.params) {
    Expression? a;
    if (p.isNamed) {
      a = named.remove(p.name);
    } else if (pi < positional.length) {
      a = positional[pi++];
    }
    if (a != null) {
      bindExpr[p.name] = a;
      bind[p.name] = sliceOf(rw, a);
    } else if (p.defaultText != null) {
      bind[p.name] = p.defaultText!;
      bindExpr[p.name] = null;
    } else if (!p.isRequired) {
      bind[p.name] = 'null';
      bindExpr[p.name] = null;
    } else {
      return inconclusive('required parameter `${p.name}` has no argument');
    }
  }
  if (pi < positional.length || named.isNotEmpty)
    return inconclusive(
      'replacement passes arguments the util does not declare',
    );

  // Parse the util body expression for substitution.
  final Expression body = util.bodyNode!;
  final int boff = body.offset;
  final Set<String> paramNames = util.params
      .map((UtilParam p) => p.name)
      .toSet();
  final Set<String> locals = declaredNames(body);

  // Uses per param.
  final VarRefCollector col = VarRefCollector(paramNames.difference(locals));
  body.accept(col);
  final Map<String, List<SimpleIdentifier>> uses =
      <String, List<SimpleIdentifier>>{};
  for (final SimpleIdentifier r in col.refs) {
    uses.putIfAbsent(r.name, () => <SimpleIdentifier>[]).add(r);
  }

  // Hygiene: body locals that collide with free identifiers of the actuals.
  final Set<String> actualIds = <String>{};
  for (final Expression? e in bindExpr.values) {
    if (e != null) actualIds.addAll(identifiersIn(e));
  }
  if (receiver != null) actualIds.addAll(identifiersIn(receiver));
  actualIds.addAll(identifiersIn(rootNode));
  final Map<String, String> localRename = <String, String>{};
  var fresh = 0;
  for (final String l in locals) {
    if (actualIds.contains(l) || l == util.name)
      localRename[l] = '_h${fresh++}_$l';
  }

  final List<_Edit> edits = <_Edit>[];
  final List<String> tempBound = <String>[];
  final List<String> impureOrder = <String>[];
  var eagerLazy = false;
  for (final UtilParam p in util.params) {
    final Expression? ae = bindExpr[p.name];
    final String text = bind[p.name]!;
    final List<SimpleIdentifier> us =
        uses[p.name] ?? const <SimpleIdentifier>[];
    final bool pure = ae == null || isPureExpression(ae);
    final bool atom = ae == null || isLiteralOrIdent(ae);
    if (!pure) {
      impureOrder.add(p.name);
      if (us.length > 1) {
        tempBound.add(p.name);
        hz.add(
          Hazard(
            'double-eval',
            HazardSeverity.review,
            'argument for `${p.name}` is side-effecting and the util uses it ${us.length} times: the call evaluates it once, so a temp is required and the original must be checked for evaluation count',
            layer: 'L1',
          ),
        );
      }
      if (us.isEmpty) {
        hz.add(
          Hazard(
            'arg-unused',
            HazardSeverity.review,
            'side-effecting argument for `${p.name}` is evaluated by the call but never used by the util body',
            layer: 'L1',
          ),
        );
      }
      if (us.any((SimpleIdentifier u) => _isLazyPosition(u, body)))
        eagerLazy = true;
    }
    if (!atom || !pure) {
      // keep as-is; wrap for precedence
    }
    for (final SimpleIdentifier u in us) {
      final String t = ae == null ? text : _paren(ae, text);
      edits.add(_Edit(u.offset - boff, u.end - boff, t));
    }
  }
  if (eagerLazy) {
    hz.add(
      Hazard(
        'eager-vs-lazy',
        HazardSeverity.hard,
        'a side-effecting argument is used only in a short-circuit/conditional/closure position inside the util: passing it as an argument evaluates it eagerly',
        layer: 'L1',
      ),
    );
  }
  // Evaluation order of impure args: first use order in body must equal arg order.
  if (impureOrder.length > 1) {
    final List<int> firsts = impureOrder
        .map(
          (String n) =>
              (uses[n]?.isEmpty ?? true) ? 1 << 30 : uses[n]!.first.offset,
        )
        .toList();
    for (var i = 1; i < firsts.length; i++) {
      if (firsts[i] < firsts[i - 1]) {
        hz.add(
          Hazard(
            'arg-order',
            HazardSeverity.review,
            'side-effecting arguments are used in a different order than they are passed',
            layer: 'L1',
          ),
        );
        break;
      }
    }
  }
  // Locals rename.
  if (localRename.isNotEmpty) {
    final _LocalRenamer lr = _LocalRenamer(localRename.keys.toSet());
    body.accept(lr);
    for (final SimpleIdentifier id in lr.ids) {
      edits.add(_Edit(id.offset - boff, id.end - boff, localRename[id.name]!));
    }
    // Typed as Token (was dynamic): dynamic offsets/ends failed
    // argument_type_not_assignable against _Edit's int parameters.
    for (final Token t in lr.decls) {
      edits.add(_Edit(t.offset - boff, t.end - boff, localRename[t.lexeme]!));
    }
  }
  // this / implicit this.
  if (member && receiver != null) {
    final String rtext = _paren(receiver, sliceOf(rw, receiver));
    final _ThisFinder tf = _ThisFinder(paramNames.union(locals));
    body.accept(tf);
    for (final ThisExpression t in tf.thises) {
      edits.add(_Edit(t.offset - boff, t.end - boff, rtext));
    }
    for (final AstNode n in tf.implicit) {
      edits.add(_Edit(n.offset - boff, n.offset - boff, '$rtext.'));
    }
  }

  // Apply edits (descending), dropping overlapping ones.
  edits.sort((_Edit a, _Edit b) => b.start.compareTo(a.start));
  var bodyText = util.bodyText;
  int? lastStart;
  for (final _Edit e in edits) {
    if (lastStart != null && e.end > lastStart) continue;
    bodyText = bodyText.replaceRange(e.start, e.end, e.text);
    lastStart = e.start;
  }

  // Splice into the replacement.
  final String replText = rw.text;
  final int cs = call.offset;
  int ce = call.end;
  var spliceStart = cs;
  // For member calls with a receiver the call node already includes the receiver.
  final AstNode? par = call.parent;
  final bool noParen =
      par is ExpressionStatement ||
      par is ReturnStatement ||
      par is ArgumentList ||
      par is NamedExpression ||
      par is VariableDeclaration ||
      par is ParenthesizedExpression ||
      par is ListLiteral ||
      par is InterpolationExpression ||
      par is ExpressionFunctionBody ||
      par is AwaitExpression && false;
  final String inlinedExpr = noParen ? bodyText : '($bodyText)';
  final String spliced = replText.replaceRange(spliceStart, ce, inlinedExpr);
  final int bodyStartInText = rw.prefixLen;
  final int endTrim = spliced.lastIndexOf('}');
  var inlinedSnippet = spliced.substring(bodyStartInText, endTrim).trim();
  if (rw.isExpression && inlinedSnippet.endsWith(';'))
    inlinedSnippet = inlinedSnippet.substring(0, inlinedSnippet.length - 1);

  final List<Hazard> awaitH = <Hazard>[];
  if (util.isAsync)
    awaitH.add(
      const Hazard(
        'async-util',
        HazardSeverity.review,
        'util is async: callers must await the Future',
        layer: 'L1',
      ),
    );
  hz.addAll(awaitH);

  // Compare.
  final List<String>? a = canonTokens(inlinedSnippet);
  final List<String>? b = canonTokens(req.original);
  if (a == null || b == null) {
    return RoundTrip(
      res(
        LayerStatus.inconclusive,
        AssuranceLabel.review,
        'a side does not parse after inlining',
      ),
      hz,
      inlined: inlinedSnippet,
      tempBound: tempBound,
    );
  }
  if (tempBound.isNotEmpty) {
    // Direct (duplicating) substitution equals the original => original evaluated it many times, replacement once.
    return RoundTrip(
      res(
        LayerStatus.inconclusive,
        AssuranceLabel.review,
        'a side-effecting argument must be bound to a temp (evaluation count differs from the original)',
        <String>['temps: ${tempBound.join(', ')}'],
      ),
      hz,
      inlined: inlinedSnippet,
      tempBound: tempBound,
    );
  }
  if (_eq(a, b)) {
    return RoundTrip(
      res(
        LayerStatus.passed,
        AssuranceLabel.proven,
        'token-identical modulo renaming',
      ),
      hz,
      inlined: inlinedSnippet,
    );
  }
  final (List<String> ra, List<String> rb, List<String> rules) = applyRules(
    a,
    b,
    req.original,
  );
  if (rules.isNotEmpty && _eq(ra, rb)) {
    return RoundTrip(
      res(
        LayerStatus.passed,
        AssuranceLabel.verified,
        'equal after documented rewrites: ${rules.join(', ')}',
        rules,
      ),
      hz,
      inlined: inlinedSnippet,
      rules: rules,
    );
  }
  final int d = _firstDiff(ra, rb);
  return RoundTrip(
    res(
      LayerStatus.failed,
      AssuranceLabel.review,
      'differs at token $d: `${d < ra.length ? ra[d] : '<end>'}` vs `${d < rb.length ? rb[d] : '<end>'}`',
      <String>['inlined: ${ra.join(' ')}', 'original: ${rb.join(' ')}'],
    ),
    hz,
    inlined: inlinedSnippet,
  );
}

bool _eq(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

int _firstDiff(List<String> a, List<String> b) {
  final int n = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    if (a[i] != b[i]) return i;
  }
  return n;
}

/// The small, documented rewrite set (R-class). Each rule is semantics
/// preserving by construction; the rules applied are returned for evidence.
///
/// R1 tail `return e;` <-> expression; R2 single-statement block unwrapping;
/// R3 `!(a == b)` <-> `a != b` (and `!(a != b)` <-> `a == b`);
/// R4 pure single-use temp inline (`final t = pure; ... t ...`).
(List<String>, List<String>, List<String>) applyRules(
  List<String> a,
  List<String> b,
  String originalSource,
) {
  final List<String> rules = <String>[];
  List<String> x = a;
  List<String> y = b;
  // R4 on the original side (needs AST).
  final List<String>? inl = _inlinePureTemps(originalSource);
  if (inl != null && !_eq(inl, y)) {
    y = inl;
    rules.add('R4:pure-temp-inline');
  }
  final bool xr = x.isNotEmpty && x.first == 'return';
  final bool yr = y.isNotEmpty && y.first == 'return';
  if (xr != yr) {
    if (xr) x = x.sublist(1);
    if (yr) y = y.sublist(1);
    rules.add('R1:tail-return');
  }
  final List<String> x2 = _unwrapBlock(x);
  final List<String> y2 = _unwrapBlock(y);
  if (!_eq(x2, x) || !_eq(y2, y)) {
    rules.add('R2:block-unwrap');
    x = x2;
    y = y2;
  }
  final List<String> x3 = _negatedEq(x);
  final List<String> y3 = _negatedEq(y);
  if (!_eq(x3, x) || !_eq(y3, y)) {
    rules.add('R3:negated-equality');
    x = x3;
    y = y3;
  }
  return (x, y, rules);
}

List<String> _unwrapBlock(List<String> t) {
  if (t.length >= 3 && t.first == '{' && t.last == '}') {
    var depth = 0;
    for (var i = 0; i < t.length; i++) {
      if (t[i] == '{') depth++;
      if (t[i] == '}') depth--;
      if (depth == 0 && i < t.length - 1) return t;
    }
    final List<String> inner = t.sublist(1, t.length - 1);
    // exactly one statement: a single trailing `;` at depth 0
    var d = 0;
    var semis = 0;
    for (final String s in inner) {
      if (s == '{' || s == '(' || s == '[') d++;
      if (s == '}' || s == ')' || s == ']') d--;
      if (s == ';' && d == 0) semis++;
    }
    if (semis == 1 && inner.last == ';' && !inner.contains('{')) return inner;
  }
  return t;
}

List<String> _negatedEq(List<String> t) {
  final List<String> out = <String>[];
  for (var i = 0; i < t.length; i++) {
    if (t[i] == '!' && i + 1 < t.length && t[i + 1] == '(') {
      var depth = 0;
      var j = i + 1;
      for (; j < t.length; j++) {
        if (t[j] == '(') depth++;
        if (t[j] == ')') {
          depth--;
          if (depth == 0) break;
        }
      }
      if (j < t.length) {
        final List<String> inner = t.sublist(i + 2, j);
        var d = 0;
        int? opAt;
        var ops = 0;
        for (var k = 0; k < inner.length; k++) {
          final String s = inner[k];
          if (s == '(' || s == '[' || s == '{') d++;
          if (s == ')' || s == ']' || s == '}') d--;
          if (d == 0 &&
              const <String>{
                '&&',
                '||',
                '??',
                '?',
                ':',
                '<',
                '>',
                '<=',
                '>=',
                '+',
                '-',
                '*',
                '/',
                '=',
                '..',
              }.contains(s))
            ops += 2;
          if (d == 0 && (s == '==' || s == '!=')) {
            opAt = k;
            ops++;
          }
        }
        if (opAt != null && ops == 1) {
          out.addAll(inner.sublist(0, opAt));
          out.add(inner[opAt] == '==' ? '!=' : '==');
          out.addAll(inner.sublist(opAt + 1));
          i = j;
          continue;
        }
      }
    }
    out.add(t[i]);
  }
  return out;
}

/// R4: `final t = <pure>; ... t ...` with a single non-lazy use -> inline.
List<String>? _inlinePureTemps(String original) {
  final WrappedSnippet w = wrapSnippet(original);
  if (w.hasErrors || w.isExpression) return null;
  final List<Statement> st = w.statements;
  if (st.length < 2) return null;
  var text = w.text;
  var changed = false;
  // Work on source text of the whole body; repeat for leading decls.
  final List<Statement> rest = List<Statement>.of(st);
  while (rest.length >= 2 && rest.first is VariableDeclarationStatement) {
    final VariableDeclarationStatement vs =
        rest.first as VariableDeclarationStatement;
    if (vs.variables.variables.length != 1) break;
    final VariableDeclaration v = vs.variables.variables.first;
    final Expression? init = v.initializer;
    if (init == null || vs.variables.isLate || !isPureExpression(init)) break;
    final String name = v.name.lexeme;
    final VarRefCollector c = VarRefCollector(<String>{name});
    for (final Statement s in rest.skip(1)) {
      s.accept(c);
    }
    if (c.refs.length != 1) break;
    final SimpleIdentifier use = c.refs.single;
    // not inside closure/lazy position, not an assignment target
    var bad = false;
    for (AstNode? n = use; n != null; n = n.parent) {
      if (n is FunctionExpression ||
          n is ForStatement ||
          n is WhileStatement ||
          n is DoStatement)
        bad = true;
      if (n is Statement && rest.contains(n)) break;
    }
    if (_isLazyPosition(use, use.thisOrAncestorOfType<Statement>() ?? use))
      bad = true;
    if (use.parent is AssignmentExpression &&
        (use.parent as AssignmentExpression).leftHandSide == use)
      bad = true;
    if (bad) break;
    final String initText = text.substring(init.offset, init.end);
    // Replace use then delete the declaration statement.
    text = text.replaceRange(use.offset, use.end, _paren(init, initText));
    text = text.replaceRange(vs.offset, vs.end, '');
    changed = true;
    final r = parseString(content: text, throwIfDiagnostics: false);
    if (r.errors.isNotEmpty) return null;
    final FunctionDeclaration fd =
        r.unit.declarations.first as FunctionDeclaration;
    rest
      ..clear()
      ..addAll(
        (fd.functionExpression.body as BlockFunctionBody).block.statements,
      );
    // positions shift; restart cleanly
    if (rest.length >= 2 && rest.first is VariableDeclarationStatement) {
      // continue loop with new text (offsets now refer to new text)
    }
  }
  if (!changed) return null;
  final String inner = text.substring(
    snippetPrefix.length,
    text.lastIndexOf('}'),
  );
  return canonTokens(inner);
}

class _LocalRenamer extends RecursiveAstVisitor<void> {
  _LocalRenamer(this.names);
  final Set<String> names;
  final List<SimpleIdentifier> ids = <SimpleIdentifier>[];
  // Declaration name tokens to rename; all entries are Tokens.
  final List<Token> decls = <Token>[];
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (names.contains(node.name) && isVariableReference(node)) ids.add(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    if (names.contains(node.name.lexeme)) decls.add(node.name);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    if (names.contains(node.name.lexeme)) decls.add(node.name);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter node) {
    final n = node.name;
    if (n != null && names.contains(n.lexeme)) decls.add(n);
    super.visitSimpleFormalParameter(node);
  }
}

class _ThisFinder extends RecursiveAstVisitor<void> {
  _ThisFinder(this.known);
  final Set<String> known;
  final List<ThisExpression> thises = <ThisExpression>[];
  final List<AstNode> implicit = <AstNode>[];
  @override
  void visitThisExpression(ThisExpression node) => thises.add(node);

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.target == null && !known.contains(node.methodName.name))
      implicit.add(node.methodName);
    super.visitMethodInvocation(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!isVariableReference(node) || known.contains(node.name)) return;
    final AstNode? p = node.parent;
    if (p is MethodInvocation || p is NamedExpression) return;
    final String n = node.name;
    if (n == 'null' || n == 'true' || n == 'false') return;
    // Lowercase bare identifier in an extension body: an implicit-this member (or a top-level name; a wrong guess only causes a mismatch).
    if (n.isNotEmpty && n[0].toLowerCase() == n[0] && n[0] != '_')
      implicit.add(node);
  }
}

class _CallFinder extends RecursiveAstVisitor<void> {
  _CallFinder(this.name, this.getter);
  final String name;
  final bool getter;
  AstNode? found;
  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (found == null && node.methodName.name == name && !getter) {
      found = node;
      return;
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (found == null && getter && node.propertyName.name == name) {
      found = node;
      return;
    }
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (found == null && getter && node.identifier.name == name) {
      found = node;
      return;
    }
    super.visitPrefixedIdentifier(node);
  }
}
