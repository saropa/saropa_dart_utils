/// Call-expansion ("inlining") of function bodies with hygiene.
///
/// Reuses the same mechanical rewrite the assurance ladder needs (plan 04,
/// L1: substitute arguments, splice the body at the call site, canonicalise).
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/precedence.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import '../normalize/normalize.dart';
import 'index.dart';
import 'model.dart';

/// A bound argument: source text and whether it is safe as a postfix target.
class Binding {
  const Binding(this.text, {required this.prec, required this.pure});
  final String text;
  final Precedence prec;
  final bool pure;

  /// Safe as a postfix/selector target without parentheses.
  bool get atom => prec >= Precedence.postfix;
}

/// True when [arg] (precedence [p]) replacing [child] under [parent] needs
/// parentheses to keep the same parse.
bool needParen(
  Precedence p,
  AstNode? parent,
  AstNode child, {
  required bool postfix,
}) {
  if (postfix) return p < Precedence.postfix;
  if (_parenFree(parent, child)) return false;
  if (parent is BinaryExpression) {
    final pp = parent.precedence;
    if (p < pp) return true;
    return p == pp && parent.rightOperand == child;
  }
  if (parent is ConditionalExpression) {
    return parent.condition == child
        ? p <= Precedence.conditional
        : p < Precedence.conditional;
  }
  if (parent is PrefixExpression || parent is AwaitExpression)
    return p < Precedence.prefix;
  if (parent is AsExpression || parent is IsExpression)
    return p <= Precedence.relational;
  return p < Precedence.postfix;
}

/// Outcome of expanding one function.
class Expansion {
  Expansion(this.text);

  /// `void f(params) { ... }` canonical wrapper with callees spliced in.
  String text;
  final List<String> inlined = <String>[];
  final List<String> caveats = <String>[];
  final List<String> refused = <String>[];
  bool budgetHit = false;
}

const Set<String> _coreFns = <String>{
  'print',
  'identical',
  'min',
  'max',
  'sqrt',
  'pow',
  'log',
  'exp',
  'sin',
  'cos',
  'tan',
  'atan2',
  'throw',
  'assert',
  'int',
  'double',
  'num',
  'String',
  'List',
  'Map',
  'Set',
  'Duration',
  'DateTime',
};

bool _isPure(Expression e) {
  var ok = true;
  e.accept(_Impure(() => ok = false));
  return ok;
}

class _Impure extends RecursiveAstVisitor<void> {
  _Impure(this.bad);
  final void Function() bad;
  @override
  void visitMethodInvocation(MethodInvocation n) => bad();
  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation n) =>
      bad();
  @override
  void visitAssignmentExpression(AssignmentExpression n) => bad();
  @override
  void visitAwaitExpression(AwaitExpression n) => bad();
  @override
  void visitCascadeExpression(CascadeExpression n) => bad();
  @override
  void visitThrowExpression(ThrowExpression n) => bad();
  @override
  void visitInstanceCreationExpression(InstanceCreationExpression n) {
    if (!n.isConst) bad();
    super.visitInstanceCreationExpression(n);
  }

  @override
  void visitPostfixExpression(PostfixExpression n) {
    if (n.operator.type == TokenType.PLUS_PLUS ||
        n.operator.type == TokenType.MINUS_MINUS)
      bad();
    super.visitPostfixExpression(n);
  }

  @override
  void visitPrefixExpression(PrefixExpression n) {
    if (n.operator.type == TokenType.PLUS_PLUS ||
        n.operator.type == TokenType.MINUS_MINUS)
      bad();
    super.visitPrefixExpression(n);
  }
}

bool _parenFree(AstNode? parent, AstNode n) =>
    parent is ArgumentList ||
    parent is ExpressionStatement ||
    parent is ReturnStatement ||
    (parent is VariableDeclaration && parent.initializer == n) ||
    parent is ParenthesizedExpression ||
    parent is NamedExpression ||
    parent is ListLiteral ||
    parent is MapLiteralEntry ||
    parent is InterpolationExpression ||
    (parent is AssignmentExpression && parent.rightHandSide == n) ||
    (parent is IfStatement && parent.expression == n) ||
    (parent is WhileStatement && parent.condition == n) ||
    parent is ExpressionFunctionBody;

int _editSeq = 0;

class _Edit {
  _Edit(this.start, this.end, this.text) : seq = _editSeq++;
  final int start;
  final int end;
  final String text;
  final int seq;
}

class _Hoist {
  _Hoist(this.stmt, this.text);
  final AstNode stmt;
  final String text;
}

String _apply(String src, int start, int end, List<_Edit> edits) {
  final es = edits.where((e) => e.start >= start && e.end <= end).toList()
    ..sort(
      (a, b) => a.start != b.start
          ? a.start.compareTo(b.start)
          : a.seq.compareTo(b.seq),
    );
  final sb = StringBuffer();
  var pos = start;
  for (final e in es) {
    if (e.start < pos) continue;
    sb.write(src.substring(pos, e.start));
    sb.write(e.text);
    pos = e.end;
  }
  sb.write(src.substring(pos, end));
  return sb.toString();
}

class _Instance {
  _Instance(this.stmts, this.expr, this.exprPrec);
  final List<String> stmts;
  final String? expr;
  final Precedence? exprPrec;
}

bool isTargetCtx(Expression m) {
  final p = m.parent;
  return p is PrefixedIdentifier && p.prefix == m ||
      p is MethodInvocation && p.target == m ||
      p is PropertyAccess && p.target == m ||
      p is IndexExpression && p.target == m;
}

/// Expands functions to a depth, memoised per (fn, depth).
class Expander {
  Expander(this.index, {this.maxDepth = 2, this.budgetTokens = 800});
  final FnIndex index;
  final int maxDepth;
  final int budgetTokens;
  final Map<String, Expansion> _memo = <String, Expansion>{};
  final Map<String, int> _tokMemo = <String, int>{};
  int _fresh = 0;
  List<_Hoist> _pending = <_Hoist>[];

  List<ParamInfo> paramsOf(FnDef f) => <ParamInfo>[
    if (f.needsReceiver) const ParamInfo('self'),
    ...f.params,
  ];

  /// Level-0 canonical text (extension receiver bound to explicit `self`).
  String base(FnDef f) {
    final raw = canonicalText(f);
    if (!f.needsReceiver) return raw;
    final inst = _instantiate(
      raw,
      const <String, Binding>{},
      recv: const Binding('self', prec: Precedence.primary, pure: true),
      renameLocals: false,
      ext: _siblings(f),
    );
    if (inst == null) return raw;
    return 'void f(${paramsOf(f).map((p) => p.name).join(', ')}) {\n${inst.stmts.join('\n')}\n}';
  }

  Set<String> _siblings(FnDef f) => <String>{
    for (final s in index.byOwner[f.owner] ?? const <FnDef>[])
      if (s.needsReceiver && s.file == f.file) s.name,
  };

  int tokens(String text) =>
      _tokMemo.putIfAbsent(text, () => normalizeSource(text).tokens.length);

  /// Callees of [f] inlined to [depth] (0 returns level 0).
  Expansion expand(FnDef f, int depth) {
    final key = '${f.id}@$depth';
    final hit = _memo[key];
    if (hit != null) return hit;
    final out = Expansion(base(f));
    _memo[key] = out;
    if (depth <= 0 || f.unsupported != null) return out;
    _expandInto(f, depth, out, null);
    return out;
  }

  /// Like [expand] but only [only] callee ids are inlined (partial level).
  Expansion expandOnly(FnDef f, Set<String> only) {
    final out = Expansion(base(f));
    _expandInto(f, 1, out, only);
    return out;
  }

  void _expandInto(FnDef f, int depth, Expansion out, Set<String>? only) {
    final src = out.text;
    final unit = parseString(content: src, throwIfDiagnostics: false).unit;
    final fd = unit.declarations.whereType<FunctionDeclaration>().firstOrNull;
    final body = fd?.functionExpression.body;
    if (fd == null || body is! BlockFunctionBody) return;
    final cands = <_Cand>[];
    body.accept(
      _CandFinder((m) {
        final r = index.resolve(m, f);
        if (r == null) return;
        final callee = r.fn;
        if (callee.unsupported != null) {
          out.refused.add('${callee.name}: ${callee.unsupported}');
          return;
        }
        if (only != null && !only.contains(callee.id)) return;
        if (index.recursive.contains(callee.id) || callee.id == f.id) {
          out.refused.add('${callee.name}: recursion cycle');
          return;
        }
        cands.add(_Cand(m, r));
      }),
    );
    if (cands.isEmpty) return;
    var budget = budgetTokens - tokens(src);
    final edits = <_Edit>[];
    final savedPending = _pending;
    _pending = <_Hoist>[];
    for (final c in cands) {
      c.classify();
    }
    // Outermost-first; nested candidates are rendered through arguments.
    cands.sort((a, b) => a.range.$1.compareTo(b.range.$1));
    late List<_Edit> Function(int, int) outerEdits;
    String renderRange(int s, int e) => _apply(src, s, e, outerEdits(s, e));
    bool inlineOne(_Cand c, List<_Edit> into) {
      final callee = c.res.fn;
      final ex = expand(callee, depth - 1);
      if (tokens(ex.text) > budget) {
        out.budgetHit = true;
        return false;
      }
      final mark = _pending.length;
      var r = _inlineCall(c, ex.text, callee, renderRange, out);
      if (r == null) {
        _pending.removeRange(mark, _pending.length);
        return false;
      }
      if (c.form != _Form.expr) {
        final mine = _pending.sublist(mark);
        _pending.removeRange(mark, _pending.length);
        if (mine.isNotEmpty) r = '${mine.map((h) => h.text).join('\n')}\n$r';
      }
      budget -= tokens(ex.text);
      into.add(_Edit(c.range.$1, c.range.$2, r));
      out.inlined.add(callee.id);
      out.caveats.addAll(ex.caveats);
      out.inlined.addAll(ex.inlined);
      if (c.res.how == 'unique-name')
        out.caveats.add('${callee.name}: resolved by unique name only');
      return true;
    }

    // Edits for outermost-in-range lookup, computed lazily.
    final done = <_Cand, _Edit?>{};
    outerEdits = (int s, int e) {
      final res = <_Edit>[];
      var pos = s;
      for (final c in cands) {
        if (c.range.$1 < pos || c.range.$2 > e) continue;
        final ed = done.putIfAbsent(c, () {
          final l = <_Edit>[];
          return inlineOne(c, l) ? l.first : null;
        });
        if (ed != null) {
          res.add(ed);
          pos = c.range.$2;
        }
      }
      return res;
    };

    final all = outerEdits(0, src.length);
    edits.addAll(all);
    for (final h in _pending) {
      edits.add(_Edit(h.stmt.offset, h.stmt.offset, '${h.text}\n'));
    }
    _pending = savedPending;
    out.text = _apply(src, 0, src.length, edits);
  }

  /// Builds the replacement text for [c]; null = refused (recorded).
  String? _inlineCall(
    _Cand c,
    String calleeText,
    FnDef callee,
    String Function(int, int) render,
    Expansion out,
  ) {
    final m = c.m;
    final params = paramsOf(callee);
    // Map args to params.
    final named = <String, Expression>{};
    final pos = <Expression>[];
    for (final a in m.argumentList.arguments) {
      if (a is NamedExpression) {
        named[a.name.label.name] = a.expression;
      } else if (a is SpreadElement) {
        out.refused.add('${callee.name}: spread argument');
        return null;
      } else {
        pos.add(a);
      }
    }
    final inputs = <String, String>{}; // param -> arg source (rendered)
    final nodes = <String, Expression?>{};
    var pi = 0;
    final order = <String>[];
    if (callee.needsReceiver) {
      final rcv = c.res.receiver;
      inputs['self'] = rcv == null ? 'self' : render(rcv.offset, rcv.end);
      nodes['self'] = rcv;
      order.add('self');
    }
    for (final p in callee.params) {
      Expression? node;
      if (p.named) {
        node = named[p.name];
      } else if (pi < pos.length) {
        node = pos[pi++];
      }
      if (node == null) {
        inputs[p.name] = p.defaultText ?? 'null';
        nodes[p.name] = null;
        continue;
      }
      inputs[p.name] = render(node.offset, node.end);
      nodes[p.name] = node;
      order.add(p.name);
    }
    if (pi < pos.length) {
      out.refused.add('${callee.name}: arity mismatch');
      return null;
    }
    // Decide binding style per param.
    final binds = <String, Binding>{};
    final temps = <String>[]; // param names needing a temp
    final tempText = <String, String>{};
    final unit = parseString(
      content: calleeText,
      throwIfDiagnostics: false,
    ).unit;
    final fd = unit.declarations.whereType<FunctionDeclaration>().first;
    final cbody = (fd.functionExpression.body as BlockFunctionBody).block;
    final counts = _useCounts(cbody, params.map((p) => p.name).toSet());
    final isE = _isEForm(cbody);
    for (final p in params) {
      final text = inputs[p.name]!;
      final node = nodes[p.name];
      final pure = node == null || _isPure(node);
      final prec = node == null ? Precedence.primary : node.precedence;
      final uc = counts[p.name] ?? const _Use(0, false, false);
      if (uc.assigned) {
        if (isE) {
          out.refused.add('${callee.name}: assigned param in expression form');
          return null;
        }
        temps.add(p.name);
        tempText[p.name] = text;
      } else if (pure) {
        binds[p.name] = Binding(text, prec: prec, pure: true);
      } else if (!isE) {
        temps.add(p.name);
        tempText[p.name] = text;
      } else {
        if (uc.count != 1 || uc.inClosure) {
          out.refused.add(
            '${callee.name}: impure argument "${p.name}" used ${uc.count}x (needs temp)',
          );
          return null;
        }
        binds[p.name] = Binding(text, prec: prec, pure: false);
        out.caveats.add(
          '${callee.name}: impure argument evaluation order assumed',
        );
      }
    }
    final id = _fresh++;
    final renames = <String, String>{for (final t in temps) t: '_i${id}_$t'};
    final inst = _instantiate(
      calleeText,
      binds,
      renames: renames,
      fresh: '_i${id}_',
      ext: const <String>{},
    );
    if (inst == null) {
      out.refused.add('${callee.name}: shadowing or unsupported construct');
      return null;
    }
    final tempDecls = <String>[
      for (final p in order)
        if (temps.contains(p)) 'final ${renames[p]} = ${tempText[p]};',
      for (final p in temps)
        if (!order.contains(p)) 'final ${renames[p]} = ${tempText[p]};',
    ];
    final s = c.stmt;
    final parent = s.parent;
    switch (c.form) {
      case _Form.expr:
        if (!isE) {
          // Hoist the callee statements before the enclosing statement.
          if (!c.hoistable) {
            out.refused.add(
              '${callee.name}: multi-statement body at non-hoistable expression position',
            );
            return null;
          }
          final last = cbody.statements.last;
          if (_returnCount(cbody) != 1 ||
              last is! ReturnStatement ||
              last.expression == null) {
            out.refused.add('${callee.name}: not a single trailing return');
            return null;
          }
          final lastText = inst.stmts.last
              .trim()
              .replaceFirst(RegExp(r'^return\s+'), '')
              .replaceFirst(RegExp(r';\s*$'), '');
          _pending.add(
            _Hoist(
              c.hoistStmt!,
              <String>[
                ...tempDecls,
                ...inst.stmts.sublist(0, inst.stmts.length - 1),
              ].join('\n'),
            ),
          );
          return needParen(
                last.expression!.precedence,
                m.parent,
                m,
                postfix: isTargetCtx(m),
              )
              ? '($lastText)'
              : lastText;
        }
        if (tempDecls.isNotEmpty) return null;
        final e = inst.expr!;
        return needParen(inst.exprPrec!, m.parent, m, postfix: isTargetCtx(m))
            ? '($e)'
            : e;
      case _Form.ret:
        if (isE) {
          return tempDecls.isEmpty
              ? 'return ${inst.expr!};'
              : _wrap(parent, <String>[...tempDecls, 'return ${inst.expr!};']);
        }
        return _wrap(parent, <String>[...tempDecls, ...inst.stmts]);
      case _Form.decl:
        final vds = s as VariableDeclarationStatement;
        final v = vds.variables.variables.first;
        final prefix = out.text.substring(vds.offset, v.initializer!.offset);
        final retCount = _returnCount(cbody);
        if (isE) {
          final e = inst.expr!;
          return _wrap(parent, <String>[...tempDecls, '$prefix$e;']);
        }
        final last = cbody.statements.last;
        if (retCount != 1 ||
            last is! ReturnStatement ||
            last.expression == null) {
          out.refused.add('${callee.name}: not a single trailing return');
          return null;
        }
        final stmts = inst.stmts.sublist(0, inst.stmts.length - 1);
        final lastText = inst.stmts.last;
        final e = lastText
            .trim()
            .replaceFirst(RegExp(r'^return\s+'), '')
            .replaceFirst(RegExp(r';\s*$'), '');
        return <String>[...tempDecls, ...stmts, '$prefix$e;'].join('\n');
      case _Form.stmt:
        if (_returnCount(cbody) > 0) {
          out.refused.add(
            '${callee.name}: return inside statement-position call',
          );
          return null;
        }
        return _wrap(parent, <String>[...tempDecls, ...inst.stmts]);
      case _Form.none:
        out.refused.add('${callee.name}: call position not inlinable');
        return null;
    }
  }

  String _wrap(AstNode? parent, List<String> stmts) =>
      parent is Block ? stmts.join('\n') : '{\n${stmts.join('\n')}\n}';

  bool _isEForm(Block b) {
    if (b.statements.length != 1) return false;
    final s = b.statements.first;
    return s is ReturnStatement && s.expression != null;
  }

  int _returnCount(Block b) {
    var n = 0;
    b.accept(_Returns(() => n++));
    return n;
  }

  Map<String, _Use> _useCounts(Block body, Set<String> names) {
    final res = <String, _Use>{};
    final v = _UseVisitor(names, res);
    body.accept(v);
    return res;
  }

  /// Applies bindings and renames to a canonical function text; returns the
  /// body statements (edited). [recv] binds `this` and implicit members.
  _Instance? _instantiate(
    String fnText,
    Map<String, Binding> binds, {
    Map<String, String> renames = const <String, String>{},
    Binding? recv,
    String? fresh,
    bool renameLocals = true,
    required Set<String> ext,
  }) {
    final unit = parseString(content: fnText, throwIfDiagnostics: false).unit;
    final fd = unit.declarations.whereType<FunctionDeclaration>().first;
    final block = (fd.functionExpression.body as BlockFunctionBody).block;
    final paramNames = <String>{
      for (final p in fd.functionExpression.parameters!.parameters)
        p.name!.lexeme,
    };
    final locals = _Locals();
    block.accept(locals);
    if (locals.names.intersection(paramNames).isNotEmpty) return null;
    final edits = <_Edit>[];
    final localRename = <String, String>{
      if (renameLocals && fresh != null)
        for (final n in locals.names) n: '$fresh$n',
    };
    for (final t in locals.tokens) {
      final r = localRename[t.lexeme];
      if (r != null) edits.add(_Edit(t.offset, t.end, r));
    }
    var ok = true;
    block.accept(
      _RefVisitor(
        (n, parent) {
          final name = n.name;
          final isCall =
              parent is MethodInvocation &&
              parent.methodName == n &&
              parent.target == null &&
              !parent.isCascaded;
          final b = binds[name];
          if (b != null &&
              paramNames.contains(name) &&
              !locals.names.contains(name)) {
            if (isCall && !RegExp(r'^\w+$').hasMatch(b.text)) {
              ok = false;
              return;
            }
            var t = b.text;
            final inInterp =
                parent is InterpolationExpression &&
                parent.leftBracket.lexeme == r'$';
            if (inInterp) {
              edits.add(_Edit(n.offset, n.end, '{$t}'));
              return;
            }
            final postfixCtx =
                parent is PrefixedIdentifier && parent.prefix == n ||
                parent is MethodInvocation && parent.target == n ||
                parent is PropertyAccess && parent.target == n ||
                parent is IndexExpression && parent.target == n;
            if (needParen(b.prec, parent, n, postfix: postfixCtx)) t = '($t)';
            edits.add(_Edit(n.offset, n.end, t));
            return;
          }
          final rn = renames[name] ?? localRename[name];
          if (rn != null &&
              (paramNames.contains(name) || locals.names.contains(name))) {
            edits.add(_Edit(n.offset, n.end, rn));
            return;
          }
          if (recv != null &&
              !paramNames.contains(name) &&
              !locals.names.contains(name)) {
            final c = name.codeUnitAt(0);
            final lower = (c >= 97 && c <= 122) || c == 95;
            final unqualCall = isCall;
            if (!lower ||
                index.topLevelNames.contains(name) ||
                _coreFns.contains(name))
              return;
            if (unqualCall &&
                !ext.contains(name) &&
                index.byName.containsKey(name) &&
                index.byName[name]!.any((f) => f.kind == OwnerKind.top)) {
              return;
            }
            final r = recv.atom ? recv.text : '(${recv.text})';
            final inInterp =
                parent is InterpolationExpression &&
                parent.leftBracket.lexeme == r'$';
            edits.add(
              _Edit(n.offset, n.end, inInterp ? '{$r.$name}' : '$r.$name'),
            );
          }
        },
        onThis: (t) {
          if (recv == null) return;
          edits.add(
            _Edit(t.offset, t.end, recv.atom ? recv.text : '(${recv.text})'),
          );
        },
      ),
    );
    if (!ok) return null;
    final stmts = <String>[
      for (final s in block.statements) _apply(fnText, s.offset, s.end, edits),
    ];
    String? expr;
    Precedence? ep;
    if (block.statements.length == 1) {
      final s = block.statements.first;
      if (s is ReturnStatement && s.expression != null) {
        final e = s.expression!;
        expr = _apply(fnText, e.offset, e.end, edits);
        ep = e.precedence;
      }
    }
    return _Instance(stmts, expr, ep);
  }
}

enum _Form { expr, ret, decl, stmt, none }

class _Cand {
  _Cand(this.m, this.res);
  final MethodInvocation m;
  final Resolved res;
  _Form form = _Form.expr;
  late AstNode stmt;
  late (int, int) range;
  AstNode? hoistStmt;
  bool hoistable = false;

  void classify() {
    final p = m.parent;
    stmt = m;
    if (p is ReturnStatement && p.expression == m) {
      form = _Form.ret;
      stmt = p;
    } else if (p is VariableDeclaration &&
        p.initializer == m &&
        p.parent is VariableDeclarationList &&
        (p.parent as VariableDeclarationList).variables.length == 1 &&
        p.parent!.parent is VariableDeclarationStatement) {
      form = _Form.decl;
      stmt = p.parent!.parent!;
    } else if (p is ExpressionStatement) {
      form = _Form.stmt;
      stmt = p;
    } else {
      form = _Form.expr;
      _hoist();
    }
    range = (stmt.offset, stmt.end);
  }
}

extension on _Cand {
  /// Hoisting the callee statements before the enclosing statement is legal
  /// when everything evaluated earlier in that statement is pure and the call
  /// is evaluated unconditionally (not under ?:, &&, ||, ??, a closure).
  void _hoist() {
    AstNode node = m;
    while (true) {
      final p = node.parent;
      if (p == null) return;
      if (p is Statement) {
        final ok =
            p.parent is Block &&
            (p is ReturnStatement ||
                p is ExpressionStatement ||
                p is VariableDeclarationStatement ||
                (p is IfStatement && p.expression == node));
        if (!ok) return;
        hoistStmt = p;
        hoistable = true;
        return;
      }
      if (p is FunctionExpression ||
          p is ConditionalExpression && p.condition != node)
        return;
      if (p is BinaryExpression && p.rightOperand == node) {
        final t = p.operator.lexeme;
        if (t == '&&' || t == '||' || t == '??') return;
      }
      if (p is AssignmentExpression && p.operator.lexeme == '??=') return;
      if (p is CascadeExpression) return;
      for (final ch in p.childEntities) {
        if (ch is AstNode && ch.end <= node.offset) {
          if (ch is Expression && !_isPure(ch)) return;
          if (ch is ArgumentList) return;
        }
      }
      if (p is ArgumentList) {
        for (final a in p.arguments) {
          if (a.end <= node.offset && !_isPure(a)) return;
        }
        // the method name/target is evaluated before arguments
        final owner = p.parent;
        if (owner is MethodInvocation &&
            owner.target != null &&
            !_isPure(owner.target!))
          return;
      }
      node = p;
    }
  }
}

class _CandFinder extends RecursiveAstVisitor<void> {
  _CandFinder(this.on);
  final void Function(MethodInvocation) on;
  @override
  void visitMethodInvocation(MethodInvocation node) {
    on(node);
    super.visitMethodInvocation(node);
  }
}

class _Returns extends RecursiveAstVisitor<void> {
  _Returns(this.on);
  final void Function() on;
  @override
  void visitReturnStatement(ReturnStatement node) {
    on();
    super.visitReturnStatement(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {}
}

class _Use {
  const _Use(this.count, this.inClosure, this.assigned);
  final int count;
  final bool inClosure;
  final bool assigned;
}

class _UseVisitor extends RecursiveAstVisitor<void> {
  _UseVisitor(this.names, this.res);
  final Set<String> names;
  final Map<String, _Use> res;
  int _closure = 0;

  @override
  void visitFunctionExpression(FunctionExpression node) {
    _closure++;
    super.visitFunctionExpression(node);
    _closure--;
  }

  @override
  void visitThisExpression(ThisExpression node) => _bump('self', node);

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!names.contains(node.name) || !isRefPos(node)) return;
    _bump(node.name, node);
  }

  void _bump(String k, AstNode node) {
    final p = node.parent;
    final asg =
        p is AssignmentExpression && p.leftHandSide == node ||
        p is PostfixExpression &&
            p.operand == node &&
            (p.operator.type == TokenType.PLUS_PLUS ||
                p.operator.type == TokenType.MINUS_MINUS) ||
        p is PrefixExpression &&
            p.operand == node &&
            (p.operator.type == TokenType.PLUS_PLUS ||
                p.operator.type == TokenType.MINUS_MINUS);
    final old = res[k] ?? const _Use(0, false, false);
    res[k] = _Use(
      old.count + 1,
      old.inClosure || _closure > 0,
      old.assigned || asg,
    );
  }
}

bool isRefPos(SimpleIdentifier n) {
  final p = n.parent;
  if (p is PrefixedIdentifier && p.identifier == n) return false;
  if (p is PropertyAccess && p.propertyName == n) return false;
  if (p is MethodInvocation &&
      p.methodName == n &&
      (p.target != null || p.isCascaded))
    return false;
  if (p is Label) return false;
  if (p is ConstructorName || p is NamedType) return false;
  return true;
}

class _RefVisitor extends RecursiveAstVisitor<void> {
  _RefVisitor(this.on, {required this.onThis});
  final void Function(SimpleIdentifier, AstNode?) on;
  final void Function(ThisExpression) onThis;
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (isRefPos(node)) on(node, node.parent);
  }

  @override
  void visitThisExpression(ThisExpression node) => onThis(node);
}

class _Locals extends RecursiveAstVisitor<void> {
  final Set<String> names = <String>{};
  final List<Token> tokens = <Token>[];
  void _add(Token t) {
    names.add(t.lexeme);
    tokens.add(t);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    _add(node.name);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    _add(node.name);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter node) {
    if (node.name != null) _add(node.name!);
    super.visitSimpleFormalParameter(node);
  }

  @override
  void visitCatchClause(CatchClause node) {
    if (node.exceptionParameter != null) _add(node.exceptionParameter!.name);
    if (node.stackTraceParameter != null) _add(node.stackTraceParameter!.name);
    super.visitCatchClause(node);
  }

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement node) {
    _add(node.functionDeclaration.name);
    super.visitFunctionDeclarationStatement(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    _add(node.name);
    super.visitDeclaredVariablePattern(node);
  }
}
