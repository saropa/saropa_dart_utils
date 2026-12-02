/// Bottom-up rewrite engine with a capped fixpoint.
///
/// `_pass` rewrites children first, then tries the rules at the node in
/// order, re-processing the result. Whole-tree passes repeat until the
/// structural key is stable (at most [maxPasses]); reaching the cap bumps
/// [capHits] (must be 0 on real corpora). Fired-rule bits OR up the tree
/// (`N.fired`, `N.dMask`), so a block's `dMask == 0` means replaceable.
library;

import 'canon_level.dart';
import 'ir.dart';
import 'rules.dart';
import 'types.dart';

class CanonEngine {
  CanonEngine({
    required CanonLevel level,
    List<Rule>? rules,
    this.maxPasses = 4,
  }) : rules = <Rule>[
          for (final r in rules ?? canonRules)
            if (r.level.n <= level.effective.n) r,
        ];

  /// Active rules in application order.
  final List<Rule> rules;

  /// Rules applicable per node kind (order preserved), built lazily.
  final Map<String, List<Rule>> _byKind = <String, List<Rule>>{};

  List<Rule> _rulesFor(String kind) => _byKind[kind] ??= <Rule>[
        for (final r in rules)
          if (r.kinds == null || r.kinds!.contains(kind)) r,
      ];
  final int maxPasses;

  /// Times a pass cap or node-step guard was hit (non-confluent / looping).
  int capHits = 0;

  /// Per-rule fire counts (rule id -> count) for regression snapshots.
  final Map<int, int> fireCounts = <int, int>{};

  N run(N root, TypeEnv env) {
    var cur = root;
    for (var pass = 0; pass < maxPasses; pass++) {
      final nx = _pass(cur, env, 0);
      if (identical(nx, cur))
        return nx; // _pass returns the same node when nothing fired
      cur = nx;
    }
    final nx = _pass(cur, env, 0);
    if (!identical(nx, cur)) capHits++;
    return nx;
  }

  N _pass(N n, TypeEnv env, int depth) {
    List<N>? nk;
    for (var i = 0; i < n.kids.length; i++) {
      final c = _pass(n.kids[i], env, depth);
      if (!identical(c, n.kids[i])) (nk ??= List<N>.of(n.kids))[i] = c;
    }
    var cur = n;
    if (nk != null) {
      var f = n.fired, d = n.dMask;
      for (final c in nk) {
        f |= c.fired;
        d |= c.dMask;
      }
      cur = n.copy(kids: nk, fired: f, dMask: d);
    }
    for (final r in _rulesFor(cur.k)) {
      if (r.typed && !env.typed) continue;
      final w = r.apply(cur, env);
      if (w == null) continue;
      if (w.node.key == cur.key) continue;
      fireCounts[r.id] = (fireCounts[r.id] ?? 0) + 1;
      final isD = r.cls == RuleClass.d || w.d;
      final m = w.node.copy(
        fired: w.node.fired | cur.fired | r.bit,
        dMask: w.node.dMask | cur.dMask | (isD ? r.bit : 0),
      );
      if (depth > 60) {
        capHits++;
        return m;
      }
      return _pass(m, env, depth + 1);
    }
    return cur;
  }
}
