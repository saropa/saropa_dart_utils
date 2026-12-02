/// First-order anti-unification (Plotkin/Reynolds lgg) over analyzer ASTs.
///
/// Public API (stable):
///  * [unify]      two nodes -> [AuResult]
///  * [unifyMany]  N nodes (cluster) -> [AuResult]
///  * [matchPattern] one-way match of a pattern (with pattern variables) against
///    a target; used by library matching to bind a util's parameters.
///
/// Rules: same node type and same child shape -> recurse; token differences or
/// shape differences -> a hole over the smallest enclosing node. Variables
/// declared inside the region are alpha-renamed (consistent renaming is not a
/// difference). Statement lists are aligned by LCS over statement text; unaligned
/// runs become statementList / optionalGap holes (Type-3 gaps).
library;

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/syntactic_entity.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'au_types.dart';
import 'source.dart';

/// Anti-unifies two nodes.
AuResult unify(
  AstNodeLike a,
  AstNodeLike b, [
  AuOptions options = const AuOptions(),
]) =>
    unifyMany(<AstNode>[a, b], options);

/// Anti-unifies a cluster. At most `options.maxOccurrences` inputs are used
/// (cost cap O(sum n^2)); [AuResult.sampledFrom] records the original count.
AuResult unifyMany(
  List<AstNodeLike> nodes, [
  AuOptions options = const AuOptions(),
]) {
  if (nodes.isEmpty) throw ArgumentError('unifyMany needs at least one node');
  final used = nodes.length > options.maxOccurrences
      ? nodes.sublist(0, options.maxOccurrences)
      : nodes;
  final e = _Engine(used, options, const <String>{});
  e.run();
  return e.result(nodes.length);
}

/// One-way match: identifiers of [pattern] named in [patternVars] match any
/// expression of [target] (consistently: a repeated variable must bind the same
/// text). Everything else must be structurally identical (modulo renaming of
/// region-bound variables). Returns null when the target does not match.
/// Each hole's [Hole.name] is the pattern variable; binding 0 is the pattern's
/// own identifier, binding 1 the target text.
AuResult? matchPattern(
  AstNodeLike pattern,
  AstNodeLike target,
  Set<String> patternVars, [
  AuOptions options = const AuOptions(),
]) {
  final e = _Engine(<AstNode>[pattern, target], options, patternVars);
  try {
    e.run();
  } on _Mismatch {
    return null;
  }
  return e.result(2);
}

class _Mismatch implements Exception {
  const _Mismatch();
}

class _Snap {
  _Snap(this.segs, this.holes, this.bound, this.env, this.pat);
  final int segs;
  final int holes;
  final int bound;
  final List<Map<String, int>> env;
  final Map<String, String> pat;
}

class _IdCollector extends RecursiveAstVisitor<void> {
  final List<SimpleIdentifier> ids = <SimpleIdentifier>[];
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) => ids.add(node);
}

class _Engine {
  _Engine(this.roots, this.opts, this.patternVars)
      : n = roots.length,
        strict = patternVars.isNotEmpty {
    srcs = [for (final r in roots) sourceOf(r)];
    env = [for (var i = 0; i < n; i++) <String, int>{}];
    pivot = opts.pivot == AuPivot.medoidByLength && n > 2 ? _medoid() : 0;
  }

  final List<AstNode> roots;
  final AuOptions opts;
  final Set<String> patternVars;
  final int n;
  final bool strict;
  late final List<String> srcs;
  late List<Map<String, int>> env;
  late final int pivot;
  final List<TemplateSegment> segs = <TemplateSegment>[];
  final List<Hole> holes = <Hole>[];
  final List<BoundVar> bound = <BoundVar>[];
  Map<String, String> pat = <String, String>{};

  int _medoid() {
    final lens = [for (final r in roots) normText(r).length];
    final idx = List<int>.generate(n, (i) => i)
      ..sort((a, b) => lens[a] != lens[b] ? lens[a].compareTo(lens[b]) : a - b);
    return idx[n ~/ 2];
  }

  void run() => _node(roots, roots[pivot].runtimeType.toString());

  AuResult result(int sampledFrom) {
    final byKey = <String, int>{};
    for (final h in holes) {
      final key = h.name != null
          ? 'p:${h.name}'
          : '${h.kind.name}\u0001${[
              for (final b in h.bindings) b.present ? b.normalized : '\u0002'
            ].join('\u0001')}';
      h.group = byKey.putIfAbsent(key, () => h.id);
    }
    return AuResult(
      nodes: roots,
      pivotIndex: pivot,
      segments: segs,
      holes: holes,
      boundVars: bound,
      sampledFrom: sampledFrom,
    );
  }

  // ---- checkpoints ----
  _Snap _snap() => _Snap(
      segs.length,
      holes.length,
      bound.length,
      [
        for (final m in env) Map<String, int>.of(m),
      ],
      Map<String, String>.of(pat));

  void _restore(_Snap s) {
    segs.length = s.segs;
    holes.length = s.holes;
    bound.length = s.bound;
    env = [for (final m in s.env) Map<String, int>.of(m)];
    pat = Map<String, String>.of(s.pat);
  }

  // ---- core recursion ----
  bool _sameType(List<AstNode> ns) =>
      ns.every((x) => x.runtimeType == ns.first.runtimeType);

  void _node(List<AstNode> ns, String path) {
    final p = ns[pivot];
    if (strict && p is SimpleIdentifier && patternVars.contains(p.name)) {
      _patternBind(ns, path);
      return;
    }
    if (!_sameType(ns)) {
      _hole(ns, path);
      return;
    }
    final snap = _snap();
    if (_structural(ns, path)) return;
    _restore(snap);
    _hole(ns, path);
  }

  bool _structural(List<AstNode> ns, String path) {
    final p = ns[pivot];
    if (p is SimpleIdentifier) return _ident(ns.cast<SimpleIdentifier>());
    if (p is Block) {
      _block(ns.cast<Block>(), path);
      return true;
    }
    if (p is BinaryExpression) {
      final ops = [for (final x in ns) (x as BinaryExpression).operator.lexeme];
      if (ops.toSet().length > 1) {
        final l = ns.map((x) => normText((x as BinaryExpression).leftOperand));
        final r = ns.map((x) => normText((x as BinaryExpression).rightOperand));
        if (l.toSet().length == 1 && r.toSet().length == 1) {
          _opHole(ns.cast<BinaryExpression>(), path);
          return true;
        }
        return false;
      }
    }
    final collapse = opts.collapseChains &&
        !strict &&
        (p is PrefixedIdentifier || p is PropertyAccess);
    final before = holes.length;
    final ok = _generic(ns, path);
    if (ok && collapse && holes.length - before >= 2) return false;
    return ok;
  }

  bool _generic(List<AstNode> ns, String path) {
    final ents = <List<SyntacticEntity>>[
      for (final x in ns) x.childEntities.toList(),
    ];
    final len = ents[pivot].length;
    if (ents.any((e) => e.length != len)) return false;
    for (var j = 0; j < len; j++) {
      final es = [for (final e in ents) e[j]];
      if (j > 0 && !_between(ents, j)) return false;
      if (es.every((e) => e is AstNode)) {
        _node(es.cast<AstNode>(), '$path/${es[pivot].runtimeType}');
      } else if (es.every((e) => e is Token)) {
        if (!_tokens(ns, es.cast<Token>())) return false;
      } else {
        return false;
      }
    }
    return true;
  }

  Token _firstTok(SyntacticEntity e) =>
      e is AstNode ? e.beginToken : e as Token;
  Token _lastTok(SyntacticEntity e) => e is AstNode ? e.endToken : e as Token;

  /// Tokens the analyzer does not expose as child entities (commas, ...)
  /// between entity j-1 and j must match across occurrences.
  bool _between(List<List<SyntacticEntity>> ents, int j) {
    final seqs = <List<String>>[];
    for (final e in ents) {
      final out = <String>[];
      var t = _lastTok(e[j - 1]).next;
      final stop = _firstTok(e[j]);
      var guard = 0;
      while (t != null && !identical(t, stop) && guard++ < 8) {
        out.add(t.lexeme);
        t = t.next;
      }
      seqs.add(out);
    }
    final ref = seqs[pivot].join(' ');
    if (seqs.any((s) => s.join(' ') != ref)) return false;
    for (final l in seqs[pivot]) {
      segs.add(TokenSegment(l));
    }
    return true;
  }

  // ---- identifiers / tokens / binding ----
  bool _ident(List<SimpleIdentifier> ns) {
    final names = [for (final x in ns) x.name];
    final ids = [for (var i = 0; i < n; i++) env[i][names[i]]];
    if (ids.every((x) => x != null) && ids.toSet().length == 1) {
      segs.add(BoundSegment(ids.first!));
      return true;
    }
    if (ids.every((x) => x == null) && names.toSet().length == 1) {
      segs.add(TokenSegment(names.first));
      return true;
    }
    return false;
  }

  bool _isDeclName(AstNode node, Token t) {
    if (node is NormalFormalParameter) return identical(node.name, t);
    if (node is VariableDeclaration) return identical(node.name, t);
    if (node is DeclaredIdentifier) return identical(node.name, t);
    if (node is CatchClauseParameter) return identical(node.name, t);
    if (node is FunctionDeclaration) return identical(node.name, t);
    if (node is MethodDeclaration) return identical(node.name, t);
    return false;
  }

  bool _tokens(List<AstNode> ns, List<Token> ts) {
    if (_isDeclName(ns[pivot], ts[pivot]) &&
        [for (var i = 0; i < n; i++) _isDeclName(ns[i], ts[i])]
            .every((b) => b)) {
      final id = bound.length;
      final names = [for (final t in ts) t.lexeme];
      bound.add(BoundVar(id, names));
      for (var i = 0; i < n; i++) {
        env[i][names[i]] = id;
      }
      segs.add(BoundSegment(id));
      return true;
    }
    final lex = ts.first.lexeme;
    if (ts.any((t) => t.lexeme != lex)) return false;
    segs.add(TokenSegment(lex));
    return true;
  }

  // ---- blocks and statement alignment ----
  void _block(List<Block> bs, String path) {
    segs.add(TokenSegment(bs[pivot].leftBracket.lexeme));
    _stmtLists(bs, path);
    segs.add(TokenSegment(bs[pivot].rightBracket.lexeme));
  }

  /// Statement texts with names declared by the list's own variable
  /// declarations replaced by a positional marker (declaration order) so
  /// renamed locals still align.
  List<String> _alphaTexts(List<Statement> stmts) {
    final names = <String, int>{};
    for (final s in stmts) {
      if (s is VariableDeclarationStatement) {
        for (final v in s.variables.variables) {
          names.putIfAbsent(v.name.lexeme, () => names.length);
        }
      }
    }
    if (names.isEmpty) return stmts.map(normText).toList();
    String one(Statement s) {
      final b = <String>[];
      Token t = s.beginToken;
      while (true) {
        final k = names[t.lexeme];
        b.add(k != null ? '\u0000v$k' : t.lexeme);
        if (identical(t, s.endToken) || t.next == null) break;
        t = t.next!;
      }
      return b.join(' ');
    }

    return [for (final s in stmts) one(s)];
  }

  List<int?> _lcsMap(List<String> a, List<String> b) {
    final la = a.length, lb = b.length;
    final dp = List.generate(la + 1, (_) => List<int>.filled(lb + 1, 0));
    for (var i = la - 1; i >= 0; i--) {
      for (var j = lb - 1; j >= 0; j--) {
        dp[i][j] = a[i] == b[j]
            ? dp[i + 1][j + 1] + 1
            : (dp[i + 1][j] >= dp[i][j + 1] ? dp[i + 1][j] : dp[i][j + 1]);
      }
    }
    final m = List<int?>.filled(la, null);
    var i = 0, j = 0;
    while (i < la && j < lb) {
      if (a[i] == b[j]) {
        m[i] = j;
        i++;
        j++;
      } else if (dp[i + 1][j] >= dp[i][j + 1]) {
        i++;
      } else {
        j++;
      }
    }
    return m;
  }

  void _stmtLists(List<Block> bs, String path) {
    final lists = [for (final b in bs) b.statements.toList()];
    final texts = [for (final l in lists) _alphaTexts(l)];
    final pl = lists[pivot];
    // anchors: pivot index -> per-occurrence index, matched in all occurrences.
    final maps = <int, List<int?>>{};
    for (var i = 0; i < n; i++) {
      if (i != pivot) maps[i] = _lcsMap(texts[pivot], texts[i]);
    }
    final anchors = <List<int>>[];
    for (var k = 0; k < pl.length; k++) {
      final row = List<int>.filled(n, 0);
      var ok = true;
      for (var i = 0; i < n; i++) {
        if (i == pivot) {
          row[i] = k;
        } else {
          final v = maps[i]![k];
          if (v == null) {
            ok = false;
            break;
          }
          row[i] = v;
        }
      }
      if (ok) anchors.add(row);
    }
    var prev = List<int>.filled(n, -1);
    var first = true;
    for (var a = 0; a <= anchors.length; a++) {
      final next =
          a < anchors.length ? anchors[a] : [for (final l in lists) l.length];
      final last = a == anchors.length;
      final starts = [for (final p in prev) p + 1];
      final lens = [for (var i = 0; i < n; i++) next[i] - starts[i]];
      if (lens.any((l) => l > 0)) {
        if (lens.toSet().length == 1) {
          for (var k = 0; k < lens.first; k++) {
            _node([for (var i = 0; i < n; i++) lists[i][starts[i] + k]], path);
          }
        } else {
          final boundary = first && last
              ? GapBoundary.only
              : first
                  ? GapBoundary.start
                  : last
                      ? GapBoundary.end
                      : GapBoundary.middle;
          _gap(bs, lists, starts, next, boundary, path);
        }
      }
      if (!last) {
        _node([for (var i = 0; i < n; i++) lists[i][next[i]]], path);
        first = false;
        prev = next;
      }
    }
  }

  void _gap(
    List<Block> bs,
    List<List<Statement>> lists,
    List<int> starts,
    List<int> ends,
    GapBoundary boundary,
    String path,
  ) {
    final bindings = <HoleBinding>[];
    var anyEmpty = false;
    for (var i = 0; i < n; i++) {
      final run = lists[i].sublist(starts[i], ends[i]);
      if (run.isEmpty) {
        anyEmpty = true;
        final at = ends[i] < lists[i].length
            ? lists[i][ends[i]].offset
            : bs[i].rightBracket.offset;
        bindings.add(
          HoleBinding(
            occurrence: i,
            offset: at,
            end: at,
            text: '',
            normalized: '',
            present: false,
          ),
        );
      } else {
        bindings.add(
          HoleBinding(
            occurrence: i,
            offset: run.first.offset,
            end: run.last.end,
            text: srcs[i].substring(run.first.offset, run.last.end),
            normalized: normTexts(run),
            present: true,
            nodes: run,
          ),
        );
      }
    }
    final ids = <int>{};
    for (var i = 0; i < n; i++) {
      ids.addAll(_boundUsed(i, lists[i].sublist(starts[i], ends[i])));
    }
    final h = Hole(
      id: holes.length,
      kind: anyEmpty ? HoleKind.optionalGap : HoleKind.statementList,
      bindings: bindings,
      path: path,
      parentType: 'Block',
      slot: 'statements',
      boundVarIds: ids.toList()..sort(),
      boundary: boundary,
      blockStart: starts[pivot],
      blockEnd: ends[pivot],
      inRootBlock: identical(bs[pivot], roots[pivot]),
      conditional: _ctx(bs[pivot], roots[pivot]).$1,
      inLoop: _ctx(bs[pivot], roots[pivot]).$2,
    );
    if (strict) throw const _Mismatch();
    holes.add(h);
    segs.add(HoleSegment(h.id));
  }

  // ---- holes ----
  Set<int> _boundUsed(int i, Iterable<AstNode> nodes) {
    final c = _IdCollector();
    for (final x in nodes) {
      x.accept(c);
    }
    return {
      for (final id in c.ids)
        if (env[i][id.name] != null) env[i][id.name]!,
    };
  }

  HoleKind _kindOf(List<AstNode> ns) {
    bool all(bool Function(AstNode) f) => ns.every(f);
    bool lit(AstNode x) =>
        x is SimpleStringLiteral ||
        x is IntegerLiteral ||
        x is DoubleLiteral ||
        x is BooleanLiteral ||
        x is NullLiteral ||
        x is SymbolLiteral ||
        (x is PrefixExpression &&
            x.operator.lexeme == '-' &&
            (x.operand is IntegerLiteral || x.operand is DoubleLiteral));
    if (all(lit)) return HoleKind.literal;
    if (all((x) => x is SimpleIdentifier || x is PrefixedIdentifier)) {
      return HoleKind.identifier;
    }
    if (all((x) => x is TypeAnnotation)) return HoleKind.type;
    if (all((x) => x is FunctionExpression)) return HoleKind.callback;
    if (all((x) => x is Statement)) return HoleKind.statementList;
    return HoleKind.expression;
  }

  (bool, bool) _ctx(AstNode node, AstNode root) {
    var cond = false, loop = false;
    AstNode child = node;
    var p = node.parent;
    while (p != null) {
      if (p is ConditionalExpression && !identical(p.condition, child)) {
        cond = true;
      } else if (p is BinaryExpression &&
          identical(p.rightOperand, child) &&
          const <String>{'??', '&&', '||'}.contains(p.operator.lexeme)) {
        cond = true;
      } else if (p is IfStatement && !identical(p.expression, child)) {
        cond = true;
      } else if (p is SwitchCase ||
          p is SwitchDefault ||
          p is SwitchPatternCase) {
        cond = true;
      } else if ((p is MethodInvocation &&
              p.isNullAware &&
              !identical(p.target, child)) ||
          (p is PropertyAccess &&
              p.isNullAware &&
              !identical(p.target, child))) {
        cond = true;
      } else if (p is ForStatement ||
          p is WhileStatement ||
          p is DoStatement ||
          p is FunctionExpression) {
        loop = true;
      }
      if (identical(p, root)) break;
      child = p;
      p = p.parent;
    }
    return (cond, loop);
  }

  String _slot(AstNode parent, AstNode child) {
    if (parent is MethodInvocation) {
      if (identical(parent.target, child)) return 'MethodInvocation.target';
      if (identical(parent.methodName, child))
        return 'MethodInvocation.methodName';
      return 'MethodInvocation.argumentList';
    }
    if (parent is ArgumentList) return 'argument';
    if (parent is NamedExpression) return 'NamedExpression.expression';
    if (parent is AssignmentExpression &&
        identical(parent.leftHandSide, child)) {
      return 'AssignmentExpression.leftHandSide';
    }
    if (parent is PrefixedIdentifier) return 'PrefixedIdentifier.part';
    if (parent is PropertyAccess) return 'PropertyAccess.part';
    if (parent is CatchClause) return 'CatchClause.body';
    if (parent is ConstructorName) return 'ConstructorName.type';
    return 'child';
  }

  void _hole(List<AstNode> ns, String path) {
    if (strict) throw const _Mismatch();
    final p = ns[pivot];
    final kind = _kindOf(ns);
    final bindings = <HoleBinding>[
      for (var i = 0; i < n; i++)
        HoleBinding(
          occurrence: i,
          offset: ns[i].offset,
          end: ns[i].end,
          text: srcs[i].substring(ns[i].offset, ns[i].end),
          normalized: normText(ns[i]),
          present: true,
          nodes: <AstNode>[ns[i]],
        ),
    ];
    final ids = <int>{
      for (var i = 0; i < n; i++) ..._boundUsed(i, <AstNode>[ns[i]]),
    };
    final c = _ctx(p, roots[pivot]);
    final h = Hole(
      id: holes.length,
      kind: kind,
      bindings: bindings,
      path: path,
      parentType: p.parent?.runtimeType.toString() ?? '',
      slot: p.parent == null ? 'root' : _slot(p.parent!, p),
      boundVarIds: ids.toList()..sort(),
      conditional: c.$1,
      inLoop: c.$2,
    );
    holes.add(h);
    segs.add(HoleSegment(h.id));
  }

  void _opHole(List<BinaryExpression> ns, String path) {
    final c = _ctx(ns[pivot], roots[pivot]);
    _node([for (final x in ns) x.leftOperand], '$path/left');
    final bindings = [
      for (var i = 0; i < n; i++)
        HoleBinding(
          occurrence: i,
          offset: ns[i].operator.offset,
          end: ns[i].operator.end,
          text: ns[i].operator.lexeme,
          normalized: ns[i].operator.lexeme,
          present: true,
        ),
    ];
    final h = Hole(
      id: holes.length,
      kind: HoleKind.operator,
      bindings: bindings,
      path: path,
      parentType: 'BinaryExpression',
      slot: 'operator',
      conditional: c.$1,
      inLoop: c.$2,
    );
    holes.add(h);
    segs.add(HoleSegment(h.id));
    _node([for (final x in ns) x.rightOperand], '$path/right');
  }

  void _patternBind(List<AstNode> ns, String path) {
    final p = ns[pivot] as SimpleIdentifier;
    if (n != 2) throw const _Mismatch();
    final target = ns[1];
    final key = normText(target);
    final prev = pat[p.name];
    if (prev != null && prev != key) throw const _Mismatch();
    pat[p.name] = key;
    final bindings = <HoleBinding>[
      HoleBinding(
        occurrence: 0,
        offset: p.offset,
        end: p.end,
        text: p.name,
        normalized: p.name,
        present: true,
        nodes: <AstNode>[p],
      ),
      HoleBinding(
        occurrence: 1,
        offset: target.offset,
        end: target.end,
        text: srcs[1].substring(target.offset, target.end),
        normalized: key,
        present: true,
        nodes: <AstNode>[target],
      ),
    ];
    final h = Hole(
      id: holes.length,
      kind: _kindOf(<AstNode>[target]),
      bindings: bindings,
      path: path,
      parentType: p.parent?.runtimeType.toString() ?? '',
      slot: p.parent == null ? 'root' : _slot(p.parent!, p),
      name: p.name,
      boundVarIds: (_boundUsed(1, <AstNode>[target]).toList()..sort()),
    );
    holes.add(h);
    segs.add(HoleSegment(h.id));
  }
}
