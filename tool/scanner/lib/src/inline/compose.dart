/// Composition and sub-method matching: partition a project statement list
/// into consecutive windows that each equal a library member, with dataflow
/// linking between windows (dynamic programming over windows).
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'expand.dart';
import 'hashing.dart';
import 'match.dart';
import 'model.dart';

/// One window of statements that equals a library member.
class WindowMatch {
  WindowMatch({
    required this.from,
    required this.to,
    required this.lib,
    required this.libLevel,
    required this.inputs,
    required this.output,
    required this.tokens,
  });
  final int from;
  final int to;
  final FnDef lib;
  final LevelHash libLevel;

  /// Project variables feeding the window, in canonical (first-use) order.
  final List<String> inputs;

  /// Live-out variable, or `return` when the window ends the function.
  final String output;
  final int tokens;
  bool linkedToNext = false;
  String? linkNote;
}

/// A proposed rewrite of part of a project function.
class Composition {
  Composition(
    this.project,
    this.windows,
    this.coverage,
    this.fidelity,
    this.proposal,
    this.notes,
    this.level,
  );
  final FnDef project;
  final List<WindowMatch> windows;
  final double coverage;
  final double fidelity;
  final String proposal;
  final List<String> notes;

  /// Project expansion level the statements came from (0 = as written).
  final int level;

  double get score => coverage * fidelity;
  bool get isComposition => windows.length >= 2;
  bool get chained => windows.any((w) => w.linkedToNext);

  Map<String, Object?> toJson() => <String, Object?>{
        'project': project.id,
        'kind': isComposition ? 'composition' : 'sub-method',
        'windows': <Object?>[
          for (final w in windows)
            <String, Object?>{
              'stmts': '${w.from}-${w.to}',
              'lib': w.lib.id,
              'libLevel': w.libLevel.level,
            },
        ],
        'coverage': coverage,
        'fidelity': fidelity,
        'score': score,
        'proposal': proposal,
        if (notes.isNotEmpty) 'notes': notes,
      };
}

class _S {
  _S(this.node, this.text, this.tokens);
  final Statement node;
  final String text;
  final int tokens;
  final Set<String> defs = <String>{};
  final List<String> uses = <String>[]; // in order, with repeats removed lazily
  final Set<String> assigned = <String>{};
  bool bad = false; // await/break/continue/yield/labels
  bool hasReturn = false;
}

class _Scan extends RecursiveAstVisitor<void> {
  _Scan(this.s);
  final _S s;
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (isRefPos(node)) s.uses.add(node.name);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    s.defs.add(node.name.lexeme);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final l = node.leftHandSide;
    if (l is SimpleIdentifier) s.assigned.add(l.name);
    super.visitAssignmentExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    final o = node.operand;
    if (o is SimpleIdentifier) s.assigned.add(o.name);
    super.visitPostfixExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    final o = node.operand;
    if (o is SimpleIdentifier &&
        (node.operator.lexeme == '++' || node.operator.lexeme == '--'))
      s.assigned.add(o.name);
    super.visitPrefixExpression(node);
  }

  @override
  void visitAwaitExpression(AwaitExpression node) => s.bad = true;
  @override
  void visitBreakStatement(BreakStatement node) => s.bad = true;
  @override
  void visitContinueStatement(ContinueStatement node) => s.bad = true;
  @override
  void visitYieldStatement(YieldStatement node) => s.bad = true;
  @override
  void visitReturnStatement(ReturnStatement node) {
    s.hasReturn = true;
    super.visitReturnStatement(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    // Closure bodies: identifiers still count as uses; returns inside do not.
    final saved = s.hasReturn;
    super.visitFunctionExpression(node);
    s.hasReturn = saved;
  }
}

/// Composition search over a project function against a library matcher.
class CompositionFinder {
  CompositionFinder(
    this.matcher, {
    this.maxWindow = 6,
    this.minWindowTokens = 10,
  });
  final InlineMatcher matcher;
  final int maxWindow;
  final int minWindowTokens;

  /// Best composition/sub-method result for [f] at expansion [level]
  /// (project helpers inlined to that depth first); null when nothing found.
  Composition? find(FnDef f, {int level = 0}) {
    if (f.unsupported != null) return null;
    final text = matcher.pEx.expand(f, level).text;
    final unit = parseString(content: text, throwIfDiagnostics: false).unit;
    final fd = unit.declarations.whereType<FunctionDeclaration>().firstOrNull;
    final body = fd?.functionExpression.body;
    if (fd == null || body is! BlockFunctionBody) return null;
    final params = <String>[
      for (final p in fd.functionExpression.parameters!.parameters)
        p.name!.lexeme,
    ];
    final stmts = <_S>[];
    for (final st in body.block.statements) {
      final s = _S(
        st,
        text.substring(st.offset, st.end),
        matcher.pEx.tokens(text.substring(st.offset, st.end)),
      );
      st.accept(_Scan(s));
      stmts.add(s);
    }
    final n = stmts.length;
    if (n == 0) return null;
    // scopeBefore[i]: names defined by params + stmts < i (top-level decls).
    final scope = <Set<String>>[];
    var cur = params.toSet();
    for (final s in stmts) {
      scope.add(<String>{...cur});
      cur = <String>{...cur, ...s.defs};
    }
    // usedAfter[j]: names used by stmts >= j.
    final usedAfter = List<Set<String>>.generate(n + 1, (_) => <String>{});
    for (var i = n - 1; i >= 0; i--) {
      usedAfter[i] = <String>{...usedAfter[i + 1], ...stmts[i].uses};
    }
    final totalTokens = stmts.fold<int>(0, (a, s) => a + s.tokens);
    final wins = <List<WindowMatch>>[
      for (var i = 0; i <= n; i++) <WindowMatch>[],
    ]; // by end index
    for (var i = 0; i < n; i++) {
      for (var j = i + 1; j <= n && j - i <= maxWindow; j++) {
        final win = stmts.sublist(i, j);
        final toks = win.fold<int>(0, (a, s) => a + s.tokens);
        if (toks < minWindowTokens) continue;
        if (win.any((s) => s.bad)) break;
        // return only allowed as the last statement of the window, at fn end
        if (win.take(win.length - 1).any((s) => s.hasReturn)) break;
        final lastReturn = win.last.node is ReturnStatement;
        if (win.last.hasReturn && !lastReturn) continue;
        if (lastReturn && j != n) continue;
        final defs = <String>{for (final s in win) ...s.defs};
        final assigned = <String>{for (final s in win) ...s.assigned};
        if (!defs.containsAll(assigned)) continue; // writes outer state
        final defined = <String>{};
        final inputs = <String>[];
        for (final s in win) {
          for (final u in s.uses) {
            if (!defined.contains(u) &&
                scope[i].contains(u) &&
                !inputs.contains(u)) inputs.add(u);
          }
          defined.addAll(s.defs);
        }
        String output;
        String bodyText;
        if (lastReturn) {
          output = 'return';
          bodyText = win.map((s) => s.text).join('\n');
        } else {
          final live = defs.intersection(usedAfter[j]).toList();
          if (live.length != 1) continue;
          output = live.single;
          bodyText = '${win.map((s) => s.text).join('\n')}\nreturn $output;';
        }
        final canon = canonicalForHash(
          'void f(${inputs.join(', ')}) {\n$bodyText\n}',
        );
        final h = matcher.hasher.hash(canon);
        final hits =
            matcher.libMap[h.exact]?.where((x) => x.$1.id != f.id).toList();
        if (hits == null || hits.isEmpty) continue;
        // Prefer public, lowest-level, shortest id.
        final sorted = [...hits]..sort((a, b) {
            final c = a.$2.level.compareTo(b.$2.level);
            if (c != 0) return c;
            final p = (a.$1.isPrivate ? 1 : 0).compareTo(
              b.$1.isPrivate ? 1 : 0,
            );
            return p != 0 ? p : a.$1.id.length.compareTo(b.$1.id.length);
          });
        wins[j].add(
          WindowMatch(
            from: i,
            to: j,
            lib: sorted.first.$1,
            libLevel: sorted.first.$2,
            inputs: inputs,
            output: output,
            tokens: toks,
          ),
        );
      }
    }
    // DP: maximise covered tokens; tie-break fewer windows.
    final best = List<int>.filled(n + 1, 0);
    final back = List<WindowMatch?>.filled(n + 1, null);
    for (var j = 1; j <= n; j++) {
      best[j] = best[j - 1];
      back[j] = null;
      for (final w in wins[j]) {
        final v = best[w.from] + w.tokens;
        if (v > best[j] ||
            (v == best[j] &&
                back[j] != null &&
                w.to - w.from > back[j]!.to - back[j]!.from)) {
          best[j] = v;
          back[j] = w;
        }
      }
    }
    final chosen = <WindowMatch>[];
    for (var j = n; j > 0;) {
      final w = back[j];
      if (w == null) {
        j--;
      } else {
        chosen.insert(0, w);
        j = w.from;
      }
    }
    if (chosen.isEmpty) return null;
    // Whole-function single window equal to a library member is a plain
    // (possibly inlined) match, already reported by InlineMatcher.
    if (chosen.length == 1 && chosen.single.from == 0 && chosen.single.to == n)
      return null;
    // Dataflow linking between consecutive chosen windows.
    final notes = <String>[];
    for (var k = 0; k + 1 < chosen.length; k++) {
      final a = chosen[k];
      final b = chosen[k + 1];
      if (a.output == 'return') continue;
      if (!b.inputs.contains(a.output)) {
        a.linkNote = 'no dataflow ${a.output} -> next window';
        continue;
      }
      // Intermediate must not be used outside window b.
      final elsewhere = <String>{
        for (var i = 0; i < n; i++)
          if ((i < b.from || i >= b.to) && i >= a.to) ...stmts[i].uses,
      };
      final glue = [for (var i = a.to; i < b.from; i++) ...stmts[i].uses];
      if (elsewhere.contains(a.output) || glue.contains(a.output)) {
        a.linkNote =
            'intermediate "${a.output}" is used outside the next window (not chained)';
        notes.add(a.linkNote!);
        continue;
      }
      a.linkedToNext = true;
    }
    final covered = chosen.fold<int>(0, (a, w) => a + w.tokens);
    final coverage = totalTokens == 0 ? 0.0 : covered / totalTokens;
    var fidelity = 1.0;
    for (final w in chosen) {
      if (w.libLevel.level > 0) fidelity = fidelity < 0.9 ? fidelity : 0.9;
      if (w.libLevel.caveats.isNotEmpty)
        fidelity = fidelity < 0.8 ? fidelity : 0.8;
    }
    if (level > 0) fidelity = fidelity < 0.9 ? fidelity : 0.9;
    return Composition(
      f,
      chosen,
      coverage,
      fidelity,
      _render(chosen, stmts),
      notes,
      level,
    );
  }

  String _call(WindowMatch w, Map<String, String> bound) {
    final m = w.lib;
    final header =
        RegExp(r'^void f\(([^)]*)\)').firstMatch(w.libLevel.text)?.group(1) ??
            '';
    final canon = header.isEmpty
        ? <String>[]
        : header.split(',').map((e) => e.trim()).toList();
    final argFor = <String, String>{};
    for (var k = 0; k < canon.length && k < w.inputs.length; k++) {
      argFor[canon[k]] = bound[w.inputs[k]] ?? w.inputs[k];
    }
    final pos = <String>[];
    final named = <String>[];
    for (final p in m.params) {
      final a = argFor[p.name];
      if (a == null) continue;
      if (p.named) {
        named.add('${p.name}: $a');
      } else {
        pos.add(a);
      }
    }
    final args = <String>[...pos, ...named].join(', ');
    if (m.needsReceiver) {
      final r = argFor['self'] ?? 'self';
      final rr = RegExp(r'^[\w$.()]+$').hasMatch(r) ? r : '($r)';
      return '$rr.${m.name}($args)';
    }
    if (m.kind == OwnerKind.classLike && m.isStatic)
      return '${m.owner}.${m.name}($args)';
    return '${m.name}($args)';
  }

  String _render(List<WindowMatch> ws, List<_S> stmts) {
    final lines = <String>[];
    final bound = <String, String>{};
    for (var k = 0; k < ws.length; k++) {
      final w = ws[k];
      final call = _call(w, bound);
      if (w.linkedToNext) {
        bound[w.output] = call;
        continue;
      }
      lines.add(
        w.output == 'return' ? 'return $call;' : 'final ${w.output} = $call;',
      );
    }
    return lines.join(' ');
  }
}
