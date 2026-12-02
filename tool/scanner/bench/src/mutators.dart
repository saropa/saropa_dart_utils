/// Mutation operators for the clone-injection benchmark. Each operator takes a
/// code unit (header + body text + footer) and returns a mutated unit, or null
/// when it is not applicable to that unit (the caller then tries another).
library;

import 'dart:math';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/analysis/utilities.dart';

/// A function-like unit: `header` ends with `{`, `footer` is `}`.
class Unit {
  Unit(this.header, this.body, this.footer);
  String header;
  String body;
  String footer;

  String get text => '$header\n$body\n$footer';
  Unit copy() => Unit(header, body, footer);
}

/// Operator metadata. [expected] is the clone type a competent detector
/// should report (T1..T4); [apply] returns null when not applicable.
class Operator {
  const Operator(this.name, this.expected, this.apply, {this.note = ''});
  final String name;
  final String expected;
  final Unit? Function(Unit u, Random rng) apply;
  final String note;
}

class _Edit {
  _Edit(this.offset, this.end, this.text);
  final int offset;
  final int end;
  final String text;
}

String _applyEdits(String s, List<_Edit> edits) {
  edits.sort((a, b) => b.offset.compareTo(a.offset));
  var out = s;
  var lastStart = s.length + 1;
  for (final e in edits) {
    if (e.end > lastStart) continue; // overlapping, skip
    out = out.replaceRange(e.offset, e.end, e.text);
    lastStart = e.offset;
  }
  return out;
}

CompilationUnit? _parse(String text, {bool requireClean = true}) {
  final r = parseString(
    content: text,
    throwIfDiagnostics: false,
    featureSet: FeatureSet.latestLanguageVersion(),
  );
  if (requireClean && r.errors.isNotEmpty) return null;
  return r.unit;
}

/// True when [text] parses with no syntax errors.
bool parsesClean(String text) => _parse(text) != null;

/// Splits a statement-list [body] into statement source strings.
List<String>? splitStatements(String body) {
  const pre = 'void _w() {\n';
  final src = '$pre$body\n}';
  final u = _parse(src);
  if (u == null) return null;
  final fn = u.declarations.first as FunctionDeclaration;
  final b = fn.functionExpression.body;
  if (b is! BlockFunctionBody) return null;
  return [for (final s in b.block.statements) src.substring(s.offset, s.end)];
}

// ---------------------------------------------------------------- token ops

Unit? _tokenEdit(Unit u, void Function(CompilationUnit, List<_Edit>) f) {
  final text = u.text;
  final unit = _parse(text);
  if (unit == null) return null;
  final edits = <_Edit>[];
  f(unit, edits);
  if (edits.isEmpty) return null;
  final out = _applyEdits(text, edits);
  if (!parsesClean(out)) return null;
  return _resplit(out);
}

/// Re-splits mutated text into header / body / footer using the original
/// header's `{` and the final `}`.
Unit? _resplit(String out) {
  final open = out.indexOf('{', _headerBraceSearchStart(out));
  final close = out.lastIndexOf('}');
  if (open < 0 || close <= open) return null;
  return Unit(
    out.substring(0, open + 1),
    out.substring(open + 2, close - 1),
    out.substring(close),
  );
}

int _headerBraceSearchStart(String s) {
  // First '{' that opens the function body: skip default-value maps in params
  // by tracking paren depth.
  var depth = 0;
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (c == '(') depth++;
    if (c == ')') depth--;
    if (c == '{' && depth == 0) return i;
  }
  return 0;
}

class _Names extends RecursiveAstVisitor<void> {
  final Map<String, int> declared = <String, int>{};
  final List<(int, int, String)> declTokens = <(int, int, String)>[];
  final List<SimpleIdentifier> uses = <SimpleIdentifier>[];

  void _decl(String name, int off, int end) {
    declared.putIfAbsent(name, () => declared.length);
    declTokens.add((off, end, name));
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    _decl(node.name.lexeme, node.name.offset, node.name.end);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter node) {
    final n = node.name;
    if (n != null) _decl(n.lexeme, n.offset, n.end);
    super.visitSimpleFormalParameter(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    _decl(node.name.lexeme, node.name.offset, node.name.end);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitCatchClauseParameter(CatchClauseParameter node) {
    _decl(node.name.lexeme, node.name.offset, node.name.end);
    super.visitCatchClauseParameter(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final p = node.parent;
    if (p is PrefixedIdentifier && p.identifier == node) return;
    if (p is PropertyAccess && p.propertyName == node) return;
    if (p is MethodInvocation && p.methodName == node && p.target != null) {
      return;
    }
    if (p is Label) return;
    uses.add(node);
  }
}

Unit? renameLocals(Unit u, Random rng) => _tokenEdit(u, (unit, edits) {
      final v = _Names();
      unit.accept(v);
      if (v.declared.isEmpty) return;
      final fnName = (unit.declarations.first is FunctionDeclaration)
          ? (unit.declarations.first as FunctionDeclaration).name.lexeme
          : '';
      String fresh(String n) => 'q${v.declared[n]}z${n.length}';
      for (final d in v.declTokens) {
        if (d.$3 == fnName) continue;
        edits.add(_Edit(d.$1, d.$2, fresh(d.$3)));
      }
      for (final s in v.uses) {
        if (v.declared.containsKey(s.name) && s.name != fnName) {
          edits.add(_Edit(s.offset, s.end, fresh(s.name)));
        }
      }
    });

class _Lits extends RecursiveAstVisitor<void> {
  final List<AstNode> lits = <AstNode>[];
  @override
  void visitIntegerLiteral(IntegerLiteral n) => lits.add(n);
  @override
  void visitDoubleLiteral(DoubleLiteral n) => lits.add(n);
  @override
  void visitSimpleStringLiteral(SimpleStringLiteral n) {
    if (n.parent is Directive) return;
    if (n.isRaw || n.isMultiline || n.value.isEmpty) return;
    lits.add(n);
  }
}

Unit? Function(Unit, Random) changeLiterals(double fraction) =>
    (Unit u, Random rng) => _tokenEdit(u, (unit, edits) {
          final v = _Lits();
          unit.accept(v);
          for (final l in v.lits) {
            if (rng.nextDouble() > fraction) continue;
            if (l is IntegerLiteral && l.value != null) {
              edits.add(_Edit(l.offset, l.end, '${l.value! + 7}'));
            } else if (l is DoubleLiteral) {
              edits.add(_Edit(l.offset, l.end, '${l.value + 0.5}'));
            } else if (l is SimpleStringLiteral) {
              edits.add(_Edit(l.end - 1, l.end - 1, 'Z'));
            }
          }
          if (edits.isEmpty && v.lits.isNotEmpty && fraction > 0) {
            final l = v.lits.first;
            if (l is IntegerLiteral && l.value != null) {
              edits.add(_Edit(l.offset, l.end, '${l.value! + 7}'));
            } else if (l is SimpleStringLiteral) {
              edits.add(_Edit(l.end - 1, l.end - 1, 'Z'));
            }
          }
        });

class _Types extends RecursiveAstVisitor<void> {
  final List<NamedType> types = <NamedType>[];
  @override
  void visitNamedType(NamedType n) {
    types.add(n);
    super.visitNamedType(n);
  }
}

const Map<String, String> _typeSwap = <String, String>{
  'int': 'num',
  'double': 'num',
  'String': 'Object',
  'bool': 'Object',
  'num': 'int',
  'List': 'Iterable',
  'Object': 'dynamic',
};

Unit? changeTypes(Unit u, Random rng) => _tokenEdit(u, (unit, edits) {
      final v = _Types();
      unit.accept(v);
      for (final t in v.types) {
        final to = _typeSwap[t.name2.lexeme];
        if (to != null) edits.add(_Edit(t.name2.offset, t.name2.end, to));
      }
    });

class _Bins extends RecursiveAstVisitor<void> {
  final List<BinaryExpression> bins = <BinaryExpression>[];
  @override
  void visitBinaryExpression(BinaryExpression n) {
    bins.add(n);
    super.visitBinaryExpression(n);
  }
}

const Map<String, String> _opSwap = <String, String>{
  '+': '-',
  '-': '+',
  '&&': '||',
  '||': '&&',
  '==': '!=',
  '!=': '==',
  '<': '>',
  '>': '<',
  '<=': '>=',
  '>=': '<=',
  '*': '/',
};

Unit? Function(Unit, Random) swapOps(int k) => (Unit u, Random rng) =>
    _tokenEdit(u, (unit, edits) {
      final v = _Bins();
      unit.accept(v);
      final el = v.bins
          .where((b) => _opSwap.containsKey(b.operator.lexeme))
          .toList()
        ..shuffle(rng);
      for (final b in el.take(k)) {
        edits.add(
          _Edit(b.operator.offset, b.operator.end, _opSwap[b.operator.lexeme]!),
        );
      }
    });

// ----------------------------------------------------------- text-level ops

/// Whitespace / comment / blank-line churn only: a Type-1 clone.
Unit? reformat(Unit u, Random rng) {
  if (u.text.contains("'''") || u.text.contains('"""')) return null;
  var depth = 0;
  final out = <String>[];
  for (final raw in u.body.split('\n')) {
    final t = raw.trim();
    if (t.isEmpty) continue;
    final closes = RegExp(r'^[})\]]+').firstMatch(t)?.group(0)?.length ?? 0;
    depth = max(0, depth - closes);
    out.add('${'    ' * (depth + 1)}$t');
    final o = RegExp(r'[{(\[]').allMatches(t).length;
    final c = RegExp(r'[})\]]').allMatches(t).length;
    depth = max(0, depth + o - (c - closes));
    if (rng.nextInt(7) == 0) out.add('    // churn ${rng.nextInt(99)}');
    if (rng.nextInt(9) == 0) out.add('');
  }
  final r = Unit(u.header, out.join('\n'), u.footer);
  return parsesClean(r.text) ? r : null;
}

Unit? exact(Unit u, Random rng) => u.copy();

Unit? Function(Unit, Random) deleteStmts(int k) => (Unit u, Random rng) {
      final s = splitStatements(u.body);
      if (s == null || s.length < 6 + k) return null;
      final idx = List<int>.generate(s.length, (i) => i)..shuffle(rng);
      final del = idx.take(k).toSet();
      return Unit(
        u.header,
        [
          for (var i = 0; i < s.length; i++)
            if (!del.contains(i)) s[i],
        ].join('\n'),
        u.footer,
      );
    };

Unit? Function(Unit, Random) insertStmts(int k) => (Unit u, Random rng) {
      final s = splitStatements(u.body);
      if (s == null) return null;
      for (var j = 0; j < k; j++) {
        final n = rng.nextInt(1000);
        final ins = <String>[
          'final int _ins$n = $n;',
          'assert($n > 0);',
          "debugPrint('step $n');",
          '_log$n();',
        ][rng.nextInt(4)];
        s.insert(rng.nextInt(s.length + 1), ins);
      }
      final r = Unit(u.header, s.join('\n'), u.footer);
      return parsesClean(r.text) ? r : null;
    };

final RegExp _word = RegExp(r'[A-Za-z_]\w*');
const Set<String> _kw = <String>{
  'final',
  'var',
  'const',
  'await',
  'null',
  'true',
  'false',
  'this',
  'if',
  'else',
  'for',
  'in',
  'is',
  'as',
  'new',
  'int',
  'double',
  'String',
  'bool',
  'num',
  'List',
  'Map',
  'Set',
  'dynamic',
  'void',
  'return',
  'late',
};

Set<String> _idents(String s) => _word
    .allMatches(s)
    .map((m) => m.group(0)!)
    .where((w) => !_kw.contains(w))
    .toSet();

bool _simpleStmt(String s) =>
    !s.startsWith('return') &&
    !s.startsWith('break') &&
    !s.startsWith('continue') &&
    !s.startsWith('throw') &&
    !s.startsWith('rethrow');

/// Swap two adjacent statements that share no identifiers (independent).
Unit? reorderIndependent(Unit u, Random rng) {
  final s = splitStatements(u.body);
  if (s == null) return null;
  final idx = List<int>.generate(s.length - 1, (i) => i)..shuffle(rng);
  for (final i in idx) {
    if (!_simpleStmt(s[i]) || !_simpleStmt(s[i + 1])) continue;
    if (_idents(s[i]).intersection(_idents(s[i + 1])).isNotEmpty) continue;
    final t = s[i];
    s[i] = s[i + 1];
    s[i + 1] = t;
    final r = Unit(u.header, s.join('\n'), u.footer);
    return parsesClean(r.text) ? r : null;
  }
  return null;
}

/// Swap two adjacent statements regardless of dependence (semantics may
/// change; still a plausible Type-3 edit).
Unit? reorderAny(Unit u, Random rng) {
  final s = splitStatements(u.body);
  if (s == null || s.length < 4) return null;
  final i = rng.nextInt(s.length - 3);
  final t = s[i];
  s[i] = s[i + 1];
  s[i + 1] = t;
  return Unit(u.header, s.join('\n'), u.footer);
}

/// Index range [a, b) of 2..4 consecutive simple, non-declaration statements.
(int, int)? _simpleRun(List<String> s, Random rng) {
  final starts = List<int>.generate(s.length, (i) => i)..shuffle(rng);
  for (final a in starts) {
    final len = 2 + rng.nextInt(3);
    if (a + len > s.length - 1) continue;
    var ok = true;
    for (var j = a; j < a + len; j++) {
      final t = s[j];
      if (!_simpleStmt(t) ||
          RegExp(
            r'^(final|var|const|late|int|double|String|bool|num|List|Map|Set|[A-Z]\w*(<[^>]*>)?\??)\s+\w+\s*(=|;)',
          ).hasMatch(t)) {
        ok = false;
        break;
      }
    }
    if (ok) return (a, a + len);
  }
  return null;
}

Unit? Function(Unit, Random) wrapRun(String open, String close) =>
    (Unit u, Random rng) {
      final s = splitStatements(u.body);
      if (s == null) return null;
      final run = _simpleRun(s, rng);
      if (run == null) return null;
      final inner = s.sublist(run.$1, run.$2).join('\n');
      s.replaceRange(run.$1, run.$2, ['$open\n$inner\n$close']);
      final r = Unit(u.header, s.join('\n'), u.footer);
      return parsesClean(r.text) ? r : null;
    };

/// `for (final x in xs) {b}` -> `xs.forEach((x) {b});` (Type-4 flavoured).
Unit? loopToForEach(Unit u, Random rng) {
  final s = splitStatements(u.body);
  if (s == null) return null;
  for (var i = 0; i < s.length; i++) {
    if (!s[i].startsWith('for')) continue;
    final un = _parse('void _w() {\n${s[i]}\n}');
    if (un == null) continue;
    final fn = un.declarations.first as FunctionDeclaration;
    final st = (fn.functionExpression.body as BlockFunctionBody)
        .block
        .statements
        .first;
    if (st is! ForStatement) continue;
    final parts = st.forLoopParts;
    if (parts is! ForEachPartsWithDeclaration || st.body is! Block) continue;
    final bodySrc = st.body.toSource();
    if (RegExp(r'\b(break|continue|return|await|yield)\b').hasMatch(bodySrc)) {
      continue;
    }
    s[i] =
        '${parts.iterable.toSource()}.forEach((${parts.loopVariable.name.lexeme}) $bodySrc);';
    final r = Unit(u.header, s.join('\n'), u.footer);
    return parsesClean(r.text) ? r : null;
  }
  return null;
}

Unit? Function(Unit, Random) chain(List<Unit? Function(Unit, Random)> ops) =>
    (Unit u, Random rng) {
      Unit? cur = u;
      for (final op in ops) {
        cur = op(cur!, rng);
        if (cur == null) return null;
      }
      return cur;
    };

/// The operator catalogue, in report order.
final List<Operator> operators = <Operator>[
  const Operator('exact', 'T1', exact),
  const Operator(
    'reformat',
    'T1',
    reformat,
    note: 'whitespace, comments, blank lines',
  ),
  const Operator('rename_locals', 'T2', renameLocals),
  Operator('literals_30pct', 'T2', changeLiterals(0.3)),
  Operator('literals_all', 'T2', changeLiterals(1.0)),
  const Operator(
    'change_types',
    'T2',
    changeTypes,
    note: 'int->num, String->Object ...',
  ),
  Operator(
    'combo_t2',
    'T2',
    chain([renameLocals, changeLiterals(1.0), reformat]),
    note: 'rename + all literals + reformat',
  ),
  Operator('swap_ops_1', 'T3', swapOps(1), note: 'one binary operator flipped'),
  Operator('swap_ops_3', 'T3', swapOps(3)),
  Operator('delete_1', 'T3', deleteStmts(1)),
  Operator('delete_2', 'T3', deleteStmts(2)),
  Operator('delete_3', 'T3', deleteStmts(3)),
  Operator('insert_1', 'T3', insertStmts(1)),
  Operator('insert_2', 'T3', insertStmts(2)),
  Operator('insert_3', 'T3', insertStmts(3)),
  const Operator('reorder_indep', 'T3', reorderIndependent),
  const Operator('reorder_any', 'T3', reorderAny),
  Operator('wrap_if', 'T3', wrapRun('if (_cond) {', '}')),
  Operator(
    'wrap_if_else',
    'T3',
    wrapRun('if (_cond) {', '} else {\n_other();\n}'),
  ),
  Operator(
    'combo_t3',
    'T3',
    chain([renameLocals, deleteStmts(1), insertStmts(1)]),
    note: 'rename + delete 1 + insert 1',
  ),
  Operator(
    'extract_callback',
    'T4',
    wrapRun('(() {', '})();'),
    note: 'statements moved into an immediately invoked closure',
  ),
  const Operator(
    'loop_to_foreach',
    'T4',
    loopToForEach,
    note: 'for-in rewritten as forEach',
  ),
];
