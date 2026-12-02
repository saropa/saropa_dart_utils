/// Rewrite rules as data: [Rule] records in [canonRules].
///
/// Every rule is oriented (one direction), declares a safety class
/// ([RuleClass.r] replacement-safe, [RuleClass.d] detection-only; a rewrite
/// may also downgrade itself to D per instance via [Rewrite.d]) and whether
/// it is `typed` (needs a proven type fact, see types.dart). Rule ids are
/// stable bit positions in the per-node fired / D masks; never renumber.
///
/// Measured frequency drove the order (plans/scanner/unified/04_beyond_renaming.md):
/// null handling, emptiness, bool folds first; loop forms after; Concat,
/// Fold, switch, cascade, `then` are deferred (see [deferredRules]).
library;

import 'canon_level.dart';
import 'ir.dart';
import 'types.dart';

enum RuleClass { r, d }

class Rewrite {
  const Rewrite(this.node, {this.d = false});
  final N node;

  /// Instance-level downgrade to detection-only.
  final bool d;
}

typedef Apply = Rewrite? Function(N n, TypeEnv env);

class Rule {
  const Rule(
    this.id,
    this.name,
    this.apply, {
    this.cls = RuleClass.r,
    this.typed = false,
    this.level = CanonLevel.cl1,
    this.kinds,
    this.negativeTwin = '',
  });

  final int id;
  final String name;
  final Apply apply;
  final RuleClass cls;
  final bool typed;
  final CanonLevel level;

  /// Node kinds the rule can match (null = any).
  final Set<String>? kinds;

  /// Short description of the caveat the rule must NOT cross (tested).
  final String negativeTwin;

  int get bit => 1 << id;
}

/// Rules documented but intentionally not implemented yet.
const Map<String, String> deferredRules = <String, String>{
  'concat':
      'CL2 string interpolation / `+` / join -> Concat (measured 0-1.0% for `+`/join)',
  'fold':
      'CL2 loop accumulate vs fold (reduce stays distinct: throws on empty)',
  'match': 'CL2 switch stmt/expr/const-map lowering (0-2%)',
  'cascade': 'CL1 cascade vs sequential statements (0%)',
  'then_await': 'CL2 Future.then vs async/await (D, 0%)',
  'return_await': 'CL2 `return await f()` -> `return f()` outside try (typed)',
  'collect_lazy': 'CL3 lazy where/map chains without materialisation (D)',
  'licm': 'CL3 loop invariant code motion (D)',
  'pdg_reorder': 'CL3 independent statement reorder (D)',
  'wl_sketch': 'CL4 WL-PDG sketch',
  'symbolic': 'CL4 symbolic normal form',
  'behavioural': 'CL4 behavioural fingerprints',
  'else_flatten': 'else-after-return flatten (measured 0 of 400 bodies)',
};

// ------------------------------------------------------------------ helpers
bool _isNull(N n) => n.k == 'lit' && n.ty == 'null';
bool _isBoolLit(N n, [bool? v]) =>
    n.k == 'lit' && n.ty == 'bool' && (v == null || n.s == '$v');
N _not(N x, N from) => from.mk('not', <N>[x]);
N _bin(String op, N l, N r, N from) => from.mk('bin', <N>[l, r], s: op);

/// `x == null` / `null == x` / `x != null`: returns (x, isEq).
(N, bool)? _nullTest(N c0) {
  final c = u(c0);
  if (c.k != 'bin' || (c.s != '==' && c.s != '!=')) return null;
  final l = u(c.kids[0]);
  final r = u(c.kids[1]);
  if (_isNull(r) && !_isNull(l)) return (l, c.s == '==');
  if (_isNull(l) && !_isNull(r)) return (r, c.s == '==');
  return null;
}

bool _simpleRef(N n) =>
    n.k == 'id' || (n.k == 'prop' && n.s == '.' && _simpleRef(u(n.kids[0])));

N? _nullAwareChain(N e, N x) {
  if (e.k != 'inv' && e.k != 'prop') return null;
  final t = u(e.kids[0]);
  if (t.key == x.key && e.s == '.') return e.copy(s: '?.');
  final inner = _nullAwareChain(t, x);
  if (inner == null) return null;
  return e.copy(kids: <N>[inner, ...e.kids.sublist(1)]);
}

/// Single `ret e` inside a block, or null.
N? _onlyReturn(N b) => b.k == 'block' &&
        b.kids.length == 1 &&
        b.kids[0].k == 'ret' &&
        b.kids[0].kids.isNotEmpty
    ? b.kids[0].kids[0]
    : null;

N _subst(N n, String from, N to) {
  if (n.k == 'id' && n.s == from) return to;
  if (n.kids.isEmpty) return n;
  return n.copy(kids: <N>[for (final c in n.kids) _subst(c, from, to)]);
}

/// `x -> body` of a one-parameter arrow lambda, or null.
(String, N, N)? _lambda1(N f0) {
  final f = u(f0);
  if (f.k != 'fn' || f.s.isNotEmpty) return null;
  final ps = f.kids[0];
  if (ps.k != 'params' || ps.kids.length != 1) return null;
  final b = f.kids[1];
  if (b.k == 'block') return null;
  return (ps.kids[0].s, b, ps.kids[0]);
}

N _fn1(N from, N param, N body) => from.mk('fn', <N>[
      from.mk('params', <N>[param]),
      body,
    ]);

// ------------------------------------------------------------------- rules
Rewrite? _litLeft(N n, TypeEnv env) {
  if (n.s != '==' && n.s != '!=') return null;
  final l = u(n.kids[0]);
  final r = u(n.kids[1]);
  if ((_isNull(l) || _isBoolLit(l)) && r.k != 'lit')
    return Rewrite(_bin(n.s, r, l, n));
  return null;
}

Rewrite? _coalesce(N n, TypeEnv env) {
  final t = _nullTest(n.kids[0]);
  if (t == null || !_simpleRef(t.$1)) return null;
  final a = u(n.kids[1]);
  final b = u(n.kids[2]);
  final x = t.$1;
  if (!t.$2 && a.key == x.key) return Rewrite(_bin('??', x, b, n));
  if (t.$2 && b.key == x.key) return Rewrite(_bin('??', x, a, n));
  return null;
}

Rewrite? _nullAware(N n, TypeEnv env) {
  final t = _nullTest(n.kids[0]);
  if (t == null || t.$1.k != 'id') return null;
  final a = u(n.kids[1]);
  final b = u(n.kids[2]);
  if (t.$2 && _isNull(a)) {
    final c = _nullAwareChain(b, t.$1);
    if (c != null) return Rewrite(c);
  }
  if (!t.$2 && _isNull(b)) {
    final c = _nullAwareChain(a, t.$1);
    if (c != null) return Rewrite(c);
  }
  return null;
}

Rewrite? _condOrient(N n, TypeEnv env) {
  final c = u(n.kids[0]);
  if (c.k == 'not')
    return Rewrite(n.copy(kids: <N>[u(c.kids[0]), n.kids[2], n.kids[1]]));
  final t = _nullTest(c);
  if (t != null && !t.$2) {
    return Rewrite(
      n.copy(
        kids: <N>[
          _bin('==', t.$1, c.mk('lit', const <N>[], s: 'null', ty: 'null'), c),
          n.kids[2],
          n.kids[1],
        ],
      ),
    );
  }
  return null;
}

Rewrite? _boolRetCond(N n, TypeEnv env) {
  final a = u(n.kids[1]);
  final b = u(n.kids[2]);
  if (_isBoolLit(a, true) && _isBoolLit(b, false)) return Rewrite(u(n.kids[0]));
  if (_isBoolLit(a, false) && _isBoolLit(b, true))
    return Rewrite(_not(u(n.kids[0]), n));
  return null;
}

Rewrite? _foldBool(N n, TypeEnv env) {
  if (n.k == 'not') {
    final x = u(n.kids[0]);
    if (x.k == 'not') return Rewrite(u(x.kids[0]));
    return null;
  }
  if (n.k == 'cond') {
    final c = u(n.kids[0]);
    if (_isBoolLit(c, true)) return Rewrite(n.kids[1]);
    if (_isBoolLit(c, false)) return Rewrite(n.kids[2]);
    return null;
  }
  // bin
  final l = u(n.kids[0]);
  final r = u(n.kids[1]);
  if (n.s == '==' || n.s == '!=') {
    for (final (lit, other) in <(N, N)>[(r, l), (l, r)]) {
      if (_isBoolLit(lit) && other.k != 'lit' && env.isBool(other)) {
        final keep = (n.s == '==') == (lit.s == 'true');
        return Rewrite(keep ? other : _not(other, n));
      }
    }
    return null;
  }
  if (n.s == '&&') {
    if (_isBoolLit(l, true)) return Rewrite(r);
    if (_isBoolLit(r, true)) return Rewrite(l);
    if (_isBoolLit(l, false)) return Rewrite(l);
  } else if (n.s == '||') {
    if (_isBoolLit(l, false)) return Rewrite(r);
    if (_isBoolLit(r, false)) return Rewrite(l);
    if (_isBoolLit(l, true)) return Rewrite(l);
  } else if (n.s == '+' || n.s == '-' || n.s == '*') {
    if (l.k == 'lit' && r.k == 'lit' && l.ty == 'int' && r.ty == 'int') {
      final a = int.tryParse(l.s);
      final b = int.tryParse(r.s);
      if (a != null && b != null) {
        final v = n.s == '+' ? a + b : (n.s == '-' ? a - b : a * b);
        if (v.abs() < 0x7fffffff && v >= 0) return Rewrite(n.lit('$v', 'int'));
      }
    }
  }
  return null;
}

Rewrite? _nnf(N n, TypeEnv env) {
  final x = u(n.kids[0]);
  if (x.k == 'lit' && x.ty == 'bool')
    return Rewrite(x.lit(x.s == 'true' ? 'false' : 'true', 'bool'));
  if (x.k != 'bin') return null;
  final a = u(x.kids[0]);
  final b = u(x.kids[1]);
  switch (x.s) {
    case '&&':
      return Rewrite(_bin('||', _not(a, n), _not(b, n), n));
    case '||':
      return Rewrite(_bin('&&', _not(a, n), _not(b, n), n));
    case '==':
      return Rewrite(_bin('!=', a, b, n));
    case '!=':
      return Rewrite(_bin('==', a, b, n));
    case '<' || '<=' || '>' || '>=':
      // NaN: only provably-int operands may flip a relational operator.
      if (!env.isInt(a) || !env.isInt(b)) return null;
      const flip = <String, String>{'<': '>=', '<=': '>', '>': '<=', '>=': '<'};
      return Rewrite(_bin(flip[x.s]!, a, b, n));
  }
  return null;
}

Rewrite? _lambdaArrow(N n, TypeEnv env) {
  final body = n.kids[1];
  final e = _onlyReturn(body);
  if (e == null) return null;
  return Rewrite(n.copy(kids: <N>[n.kids[0], e]));
}

Rewrite? _nestedIf(N n, TypeEnv env) {
  if (n.kids.length != 2) return null;
  final b = n.kids[1];
  if (b.k != 'block' || b.kids.length != 1) return null;
  final inner = b.kids[0];
  if (inner.k != 'if' || inner.kids.length != 2) return null;
  return Rewrite(
    n.copy(
      kids: <N>[_bin('&&', u(n.kids[0]), u(inner.kids[0]), n), inner.kids[1]],
    ),
  );
}

/// Block-level: `if (c) return a; [else] return b;` -> `return c ? a : b;`
Rewrite? _condLower(N n, TypeEnv env) {
  final ss = n.kids;
  for (var i = 0; i < ss.length; i++) {
    final s = ss[i];
    if (s.k != 'if') continue;
    final a = _onlyReturn(s.kids[1]);
    if (a == null) continue;
    N? b;
    var used = 1;
    if (s.kids.length == 3) {
      if (s.kids[2].k != 'block') continue;
      b = _onlyReturn(s.kids[2]);
    } else if (i + 1 < ss.length &&
        ss[i + 1].k == 'ret' &&
        ss[i + 1].kids.isNotEmpty) {
      b = ss[i + 1].kids[0];
      used = 2;
    }
    if (b == null) continue;
    final r = s.mk('ret', <N>[
      s.mk('cond', <N>[u(s.kids[0]), a, b]),
    ]);
    return Rewrite(
      n.copy(kids: <N>[...ss.sublist(0, i), r, ...ss.sublist(i + used)]),
    );
  }
  return null;
}

/// Block-level: constant `if (true/false)` folding (no declarations spliced).
Rewrite? _foldIf(N n, TypeEnv env) {
  final ss = n.kids;
  for (var i = 0; i < ss.length; i++) {
    final s = ss[i];
    if (s.k != 'if') continue;
    final c = u(s.kids[0]);
    if (!_isBoolLit(c)) continue;
    final N? pick =
        c.s == 'true' ? s.kids[1] : (s.kids.length > 2 ? s.kids[2] : null);
    if (pick != null &&
        (pick.k != 'block' || pick.kids.any((x) => x.k == 'decl'))) continue;
    final repl = pick == null ? const <N>[] : pick.kids;
    return Rewrite(
      n.copy(kids: <N>[...ss.sublist(0, i), ...repl, ...ss.sublist(i + 1)]),
    );
  }
  return null;
}

/// Block-level: statements after an unconditional return/throw/break/continue
/// are unreachable (also what makes `if (true) return a;` folding confluent).
Rewrite? _deadCode(N n, TypeEnv env) {
  final ss = n.kids;
  for (var i = 0; i + 1 < ss.length; i++) {
    final s = ss[i];
    final jumps = s.k == 'ret' ||
        s.k == 'jump' ||
        (s.k == 'expr' && u(s.kids[0]).k == 'throw');
    if (jumps) return Rewrite(n.copy(kids: ss.sublist(0, i + 1)));
  }
  return null;
}

/// Block-level: `final t = e; return t;` -> `return e;`
Rewrite? _tempRet(N n, TypeEnv env) {
  final ss = n.kids;
  for (var i = 0; i + 1 < ss.length; i++) {
    final d = ss[i];
    if (d.k != 'decl' || d.s == 'late' || d.kids.length < 2) continue;
    final name = d.kids[0].t!.lex;
    final r = ss[i + 1];
    if (r.k != 'ret' || r.kids.isEmpty) continue;
    final e = r.kids[0];
    if (e.k != 'id' || e.s != name || usesName(d.kids[1], name)) continue;
    return Rewrite(
      n.copy(
        kids: <N>[
          ...ss.sublist(0, i),
          d.mk('ret', <N>[d.kids[1]]),
          ...ss.sublist(i + 2),
        ],
      ),
    );
  }
  return null;
}

/// Block-level: loop with early `return true/false` -> `any` / `every`.
Rewrite? _anyAllLoop(N n, TypeEnv env) {
  final ss = n.kids;
  for (var i = 0; i + 1 < ss.length; i++) {
    final f = ss[i];
    if (f.k != 'foreach' || f.s == 'await') continue;
    final body = f.kids[2];
    if (body.kids.length != 1) continue;
    final iff = body.kids[0];
    if (iff.k != 'if' || iff.kids.length != 2) continue;
    final inner = iff.kids[1];
    if (inner.kids.length != 1 ||
        inner.kids[0].k != 'ret' ||
        inner.kids[0].kids.isEmpty) continue;
    final v = u(inner.kids[0].kids[0]);
    final after = ss[i + 1];
    if (!_isBoolLit(v) || after.k != 'ret' || after.kids.isEmpty) continue;
    final w = u(after.kids[0]);
    if (!_isBoolLit(w) || w.s == v.s) continue;
    final cnd = u(iff.kids[0]);
    final p = f.mk('param', const <N>[], s: f.kids[0].t!.lex, t: f.kids[0].t);
    final isAny = v.s == 'true';
    final call = f.mk(
        'inv',
        <N>[
          u(f.kids[1]),
          f.tk(isAny ? 'any' : 'every', kind: kIdent),
          f.mk('args', <N>[_fn1(f, p, isAny ? cnd : _not(cnd, f))]),
        ],
        s: '.');
    return Rewrite(
      n.copy(
        kids: <N>[
          ...ss.sublist(0, i),
          f.mk('ret', <N>[call]),
          ...ss.sublist(i + 2),
        ],
      ),
    );
  }
  return null;
}

/// `!s.any(f)` -> `s.every((x) => !body)` and `!s.every(f)` -> `s.any(..)`.
Rewrite? _quantNot(N n, TypeEnv env) {
  final c = u(n.kids[0]);
  if (c.k != 'inv' || c.s != '.') return null;
  final name = c.kids[1].t?.lex;
  if (name != 'any' && name != 'every') return null;
  final args = c.kids[2];
  if (args.kids.length != 1) return null;
  final lam = _lambda1(args.kids[0]);
  if (lam == null) return null;
  final fnN = u(args.kids[0]);
  final other = name == 'any' ? 'every' : 'any';
  return Rewrite(
    c.copy(
      kids: <N>[
        c.kids[0],
        c.kids[1].tk(other, kind: kIdent),
        args.copy(
          kids: <N>[
            fnN.copy(kids: <N>[fnN.kids[0], _not(lam.$2, n)]),
          ],
        ),
      ],
    ),
  );
}

bool _isName(N n, String name) => n.k == 'inv' && n.kids[1].t?.lex == name;

/// `s.where(p).map(f).toList()` (typed Iterable) -> `[for (x in s) if (p) f]`.
Rewrite? _collectHof(N n, TypeEnv env) {
  if (!_isName(n, 'toList') || n.s != '.' || n.kids[2].kids.isNotEmpty)
    return null;
  var t = u(n.kids[0]);
  (String, N, N)? mapL;
  (String, N, N)? whereL;
  if (_isName(t, 'map') && t.s == '.' && t.kids[2].kids.length == 1) {
    mapL = _lambda1(t.kids[2].kids[0]);
    if (mapL == null) return null;
    t = u(t.kids[0]);
  }
  if (_isName(t, 'where') && t.s == '.' && t.kids[2].kids.length == 1) {
    whereL = _lambda1(t.kids[2].kids[0]);
    if (whereL == null) return null;
    t = u(t.kids[0]);
  }
  if (mapL == null && whereL == null) return null;
  final src = t;
  final ty = env.typeOf(src);
  if (ty == null ||
      ty.nullable ||
      !const <String>{'List', 'Set', 'Iterable'}.contains(ty.base)) return null;
  final binder = (whereL ?? mapL!);
  final bName = binder.$1;
  final bParam = binder.$3;
  N elem;
  if (mapL != null) {
    if (mapL.$1 != bName && usesName(mapL.$2, bName)) return null;
    elem = mapL.$1 == bName
        ? mapL.$2
        : _subst(mapL.$2, mapL.$1, n.idn(bName, local: true));
  } else {
    elem = n.idn(bName, local: true);
  }
  N body = elem;
  if (whereL != null) body = n.mk('eif', <N>[whereL.$2, elem]);
  final decl = N('tok', t: bParam.t, off: bParam.off, end: bParam.end);
  return Rewrite(
    n.mk('list', <N>[
      n.mk('efor', <N>[decl, src, body]),
    ]),
  );
}

/// Block-level: `r = []; for (x in s) { [if (p)] r.add(f); } return r;`
Rewrite? _collectLoop(N n, TypeEnv env) {
  final ss = n.kids;
  for (var i = 0; i + 2 < ss.length; i++) {
    final d = ss[i];
    if (d.k != 'decl' || d.s == 'late' || d.kids.length != 2) continue;
    final init = u(d.kids[1]);
    if (init.k != 'list' || init.kids.isNotEmpty) continue;
    final f = ss[i + 1];
    final r = ss[i + 2];
    if (f.k != 'foreach' || f.s == 'await') continue;
    final name = d.kids[0].t!.lex;
    if (r.k != 'ret' ||
        r.kids.isEmpty ||
        r.kids[0].k != 'id' ||
        r.kids[0].s != name) continue;
    final body = f.kids[2];
    if (body.kids.length != 1) continue;
    var st = body.kids[0];
    N? cnd;
    if (st.k == 'if' && st.kids.length == 2 && st.kids[1].kids.length == 1) {
      cnd = u(st.kids[0]);
      st = st.kids[1].kids[0];
    }
    if (st.k != 'expr') continue;
    final call = u(st.kids[0]);
    if (call.k != 'inv' || call.s != '.' || call.kids[1].t?.lex != 'add')
      continue;
    final tg = u(call.kids[0]);
    if (tg.k != 'id' || tg.s != name || call.kids[2].kids.length != 1) continue;
    final elem = u(call.kids[2].kids[0]);
    if (elem.k == 'named') continue;
    final src = u(f.kids[1]);
    if (usesName(elem, name) ||
        usesName(src, name) ||
        (cnd != null && usesName(cnd, name))) continue;
    final pure = isPure(elem) && isPure(src) && (cnd == null || isPure(cnd));
    final list = f.mk('list', <N>[
      f.mk('efor', <N>[
        f.kids[0],
        src,
        cnd == null ? elem : f.mk('eif', <N>[cnd, elem]),
      ]),
    ]);
    return Rewrite(
      n.copy(
        kids: <N>[
          ...ss.sublist(0, i),
          d.mk('ret', <N>[list]),
          ...ss.sublist(i + 3),
        ],
      ),
      d: !pure,
    );
  }
  return null;
}

N _spreadList(N from, N x) => from.mk('list', <N>[
      from.mk('spread', <N>[x], s: '...'),
    ]);

/// `List.of(x)`, typed `x.toList()` and `List.from(x)` (D) -> `[...x]`.
Rewrite? _copyList(N n, TypeEnv env) {
  if (n.s != '.') return null;
  final name = n.kids[1].t?.lex;
  final args = n.kids[2].kids;
  final tg = u(n.kids[0]);
  if (tg.k == 'id' &&
      tg.s == 'List' &&
      tg.ty != 'L' &&
      args.length == 1 &&
      args[0].k != 'named') {
    if (name == 'of') return Rewrite(_spreadList(n, args[0]));
    if (name == 'from') return Rewrite(_spreadList(n, args[0]), d: true);
    return null;
  }
  if (name == 'toList' && args.isEmpty) {
    if (_isName(tg, 'map') || _isName(tg, 'where'))
      return null; // Collect owns these
    final t = env.typeOf(tg);
    if (t == null ||
        t.nullable ||
        !const <String>{'List', 'Set', 'Iterable'}.contains(t.base))
      return null;
    return Rewrite(_spreadList(n, tg));
  }
  return null;
}

/// `Ext.m(x, a)` -> `x.m(a)` when `Ext` is a known extension declaring `m`.
Rewrite? _extStatic(N n, TypeEnv env) {
  if (n.s != '.') return null;
  final tg = u(n.kids[0]);
  if (tg.k != 'id' || tg.ty == 'L') return null;
  final name = n.kids[1].t?.lex;
  final args = n.kids[2].kids;
  if (name == null || args.isEmpty || args.first.k == 'named') return null;
  if (!env.isExtension(tg.s, name)) return null;
  return Rewrite(
    n.copy(
      kids: <N>[
        args.first,
        n.kids[1],
        n.kids[2].copy(kids: args.sublist(1)),
      ],
    ),
  );
}

String _ord(N n) => (u(n).k == 'lit' ? '1' : '0') + u(n).shape;

/// Commutative operand order for provably numeric, pure pairs.
Rewrite? _commSort(N n, TypeEnv env) {
  if (n.s != '+' && n.s != '*' && n.s != '==' && n.s != '!=') return null;
  final l = u(n.kids[0]);
  final r = u(n.kids[1]);
  if (!env.isNumeric(l) || !env.isNumeric(r) || !isPure(l) || !isPure(r))
    return null;
  if (_ord(r).compareTo(_ord(l)) >= 0) return null;
  return Rewrite(_bin(n.s, r, l, n));
}

/// Relational orientation for numeric pure operands: literal on the right,
/// otherwise only `<` / `<=`.
Rewrite? _relFlip(N n, TypeEnv env) {
  const flip = <String, String>{'<': '>', '<=': '>=', '>': '<', '>=': '<='};
  final op = flip[n.s];
  if (op == null) return null;
  final l = u(n.kids[0]);
  final r = u(n.kids[1]);
  if (!env.isNumeric(l) || !env.isNumeric(r) || !isPure(l) || !isPure(r))
    return null;
  final ll = l.k == 'lit';
  final rl = r.k == 'lit';
  if (ll && !rl) return Rewrite(_bin(op, r, l, n));
  if (!ll && !rl && (n.s == '>' || n.s == '>='))
    return Rewrite(_bin(op, r, l, n));
  return null;
}

/// Emptiness predicates on proven String/List/Map/Set (D on Iterable).
Rewrite? _emptyPred(N n, TypeEnv env) {
  N? recv;
  String? pred; // isEmpty | isNotEmpty
  if (n.k == 'not') {
    final x = u(n.kids[0]);
    if (x.k == 'prop' && x.s == '.') {
      final nm = x.kids[1].t?.lex;
      if (nm == 'isEmpty' || nm == 'isNotEmpty') {
        recv = u(x.kids[0]);
        pred = nm == 'isEmpty' ? 'isNotEmpty' : 'isEmpty';
      }
    }
  } else if (n.k == 'bin') {
    var l = u(n.kids[0]);
    var r = u(n.kids[1]);
    var op = n.s;
    if (l.k == 'lit' && r.k == 'prop') {
      final t = l;
      l = r;
      r = t;
      op = const <String, String>{
            '<': '>',
            '<=': '>=',
            '>': '<',
            '>=': '<=',
          }[op] ??
          op;
    }
    if (l.k == 'prop' &&
        l.s == '.' &&
        l.kids[1].t?.lex == 'length' &&
        r.k == 'lit' &&
        r.ty == 'int') {
      final v = int.tryParse(r.s);
      final String? p = switch ((op, v)) {
        ('==', 0) || ('<=', 0) || ('<', 1) => 'isEmpty',
        ('!=', 0) || ('>', 0) || ('>=', 1) => 'isNotEmpty',
        _ => null,
      };
      if (p != null) {
        recv = u(l.kids[0]);
        pred = p;
      }
    }
  }
  if (recv == null || pred == null) return null;
  final t = env.typeOf(recv);
  if (t == null || !collectionTypes.contains(t.base)) return null;
  final res = n.mk('prop', <N>[recv, n.tk(pred, kind: kIdent)], s: '.');
  return Rewrite(res, d: t.base == 'Iterable');
}

/// `x == null || x.isEmpty` -> `x?.isEmpty ?? true` (and the `&&` dual).
Rewrite? _nullOrEmpty(N n, TypeEnv env) {
  if (n.s != '||' && n.s != '&&') return null;
  final t = _nullTest(n.kids[0]);
  if (t == null || t.$1.k != 'id') return null;
  final isOr = n.s == '||';
  if (t.$2 != isOr) return null;
  final r = u(n.kids[1]);
  if (r.k != 'prop' || r.s != '.' || u(r.kids[0]).key != t.$1.key) return null;
  final nm = r.kids[1].t?.lex;
  if (nm != (isOr ? 'isEmpty' : 'isNotEmpty')) return null;
  final ty = env.typeOf(t.$1);
  if (ty == null || !collectionTypes.contains(ty.base)) return null;
  final safe = r.copy(s: '?.');
  return Rewrite(
    _bin('??', safe, n.lit(isOr ? 'true' : 'false', 'bool'), n),
    d: ty.base == 'Iterable',
  );
}

/// The rule table. Order = default application order (priority by measured
/// frequency); results must not depend on it (confluence test).
final List<Rule> canonRules = <Rule>[
  Rule(
    0,
    'lit_left',
    _litLeft,
    kinds: const {'bin'},
    negativeTwin: 'only null/bool literals move; `==` on other types untouched',
  ),
  Rule(
    1,
    'coalesce',
    _coalesce,
    kinds: const {'cond'},
    negativeTwin:
        'x must be a simple reference; `x != null ? y : d` is not `??`',
  ),
  Rule(
    2,
    'null_aware',
    _nullAware,
    kinds: const {'cond'},
    negativeTwin:
        'receiver must be an identifier (getter would be re-evaluated)',
  ),
  Rule(
    3,
    'null_or_empty',
    _nullOrEmpty,
    typed: true,
    kinds: const {'bin'},
    negativeTwin: 'receiver type must be a proven collection; Iterable is D',
  ),
  Rule(
    4,
    'empty_pred',
    _emptyPred,
    typed: true,
    kinds: const {'bin', 'not'},
    negativeTwin:
        'unknown receiver (custom length) does not fire; Iterable is D',
  ),
  Rule(
    5,
    'bool_ret',
    _boolRetCond,
    kinds: const {'cond'},
    negativeTwin: 'only literal true/false arms',
  ),
  Rule(
    6,
    'fold_bool',
    _foldBool,
    kinds: const {'not', 'bin', 'cond'},
    negativeTwin:
        '`x == true` on bool? is not x; `x && false` keeps x evaluation',
  ),
  Rule(
    7,
    'cond_lower',
    _condLower,
    kinds: const {'block'},
    negativeTwin: 'only single-return branches; extra statements stay',
  ),
  Rule(8, 'cond_orient', _condOrient, kinds: const {'cond'}),
  Rule(
    9,
    'nnf',
    _nnf,
    kinds: const {'not'},
    negativeTwin: '`!(x<y)` on double/num/unknown is NOT `x>=y` (NaN)',
  ),
  Rule(
    10,
    'nested_if',
    _nestedIf,
    kinds: const {'if'},
    negativeTwin: 'neither if may have an else',
  ),
  Rule(11, 'lambda_arrow', _lambdaArrow, kinds: const {'fn'}),
  Rule(
    12,
    'copy_list',
    _copyList,
    typed: true,
    kinds: const {'inv'},
    negativeTwin:
        'toList(growable: false) and unknown receivers untouched; List.from is D',
  ),
  Rule(
    13,
    'ext_static',
    _extStatic,
    typed: true,
    kinds: const {'inv'},
    negativeTwin: 'a plain static `Util.m(x)` is not rewritten',
  ),
  Rule(14, 'fold_if', _foldIf, kinds: const {'block'}),
  Rule(
    22,
    'dead_code',
    _deadCode,
    kinds: const {'block'},
    negativeTwin: 'only code after a jump in the same block',
  ),
  Rule(
    15,
    'temp_ret',
    _tempRet,
    level: CanonLevel.cl2,
    kinds: const {'block'},
    negativeTwin: 'temp used elsewhere / not adjacent stays',
  ),
  Rule(
    16,
    'any_all',
    _anyAllLoop,
    level: CanonLevel.cl2,
    kinds: const {'block'},
  ),
  Rule(17, 'quant_not', _quantNot, level: CanonLevel.cl2, kinds: const {'not'}),
  Rule(
    18,
    'collect_hof',
    _collectHof,
    typed: true,
    level: CanonLevel.cl2,
    kinds: const {'inv'},
    negativeTwin: 'lazy where/map without toList is NOT a collection-for',
  ),
  Rule(
    19,
    'collect_loop',
    _collectLoop,
    level: CanonLevel.cl2,
    kinds: const {'block'},
    negativeTwin: 'impure element/filter/source => D (detection only)',
  ),
  Rule(
    20,
    'comm_sort',
    _commSort,
    typed: true,
    level: CanonLevel.cl2,
    kinds: const {'bin'},
    negativeTwin: 'String/List `+`, impure operands, && || never reordered',
  ),
  Rule(
    21,
    'rel_flip',
    _relFlip,
    typed: true,
    level: CanonLevel.cl2,
    kinds: const {'bin'},
    negativeTwin: 'unknown/non-numeric operands untouched',
  ),
];
