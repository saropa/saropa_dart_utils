/// The `Unifier` seam: binds util parameters (holes) to project expressions.
///
/// [SimpleUnifier] works on canonical token streams. A stronger AST
/// anti-unifier (lib/src/clones/au/) can replace it by implementing [Unifier]
/// and being passed to `LibMatcher(unifier: ...)`; see WIRING.md.
library;

import 'util_model.dart';

/// Template side: a util body with parameter holes.
class UnifyTemplate {
  UnifyTemplate({
    required this.tokens,
    required this.lits,
    required this.holeOfToken,
    required this.holeCount,
    this.typeParams = const <String>{},
  });

  factory UnifyTemplate.of(UtilMember m) => UnifyTemplate(
        tokens: m.tokens,
        lits: m.lits,
        holeOfToken: m.holeOfToken,
        holeCount: m.holeNames.length,
        typeParams: m.typeParams.toSet(),
      );

  final List<String> tokens;
  final Map<int, String> lits;
  final List<int> holeOfToken;
  final int holeCount;
  final Set<String> typeParams;

  /// Number of uses of each hole in the template.
  late final List<int> holeUses = () {
    final u = List<int>.filled(holeCount, 0);
    for (final h in holeOfToken) {
      if (h >= 0 && h < holeCount) u[h]++;
    }
    return u;
  }();
}

/// Target side: canonical project tokens `[start, end)`.
class UnifyTarget {
  UnifyTarget({
    required this.text,
    required this.lit,
    required this.start,
    required this.end,
    required this.isExprSpan,
    required this.isDeclInWindow,
  });

  final List<String> text;

  /// Normalised literal value per token (null when not a literal).
  final List<String?> lit;
  final int start;
  final int end;

  /// True when `[s, e)` is exactly one expression node of the project AST.
  final bool Function(int s, int e) isExprSpan;

  /// True when token `i` is the declaration of a variable inside the window.
  final bool Function(int i) isDeclInWindow;
}

/// A literal that differs between template and target.
class LitDiff {
  const LitDiff(
    this.templateIndex,
    this.targetIndex,
    this.templateValue,
    this.targetValue,
  );
  final int templateIndex;
  final int targetIndex;
  final String templateValue;
  final String targetValue;
}

/// A successful unification.
class UnifyResult {
  UnifyResult(this.holes, this.locals, this.litDiffs);

  /// Hole index -> project token range `[start, end)`.
  final Map<int, (int, int)> holes;

  /// Template local -> project local.
  final Map<String, String> locals;
  final List<LitDiff> litDiffs;
}

/// Anti-unification seam.
abstract interface class Unifier {
  /// Unifies the whole [template] with the whole window of [target].
  /// [exactLiterals] false lets literals of the same kind differ (recorded in
  /// [UnifyResult.litDiffs]). Returns null when no consistent binding exists.
  UnifyResult? unify(
    UnifyTemplate template,
    UnifyTarget target, {
    bool exactLiterals = true,
  });
}

const Set<String> _open = <String>{'(', '[', '{'};
const Set<String> _close = <String>{')', ']', '}'};

/// Token-level backtracking unifier (holes bind only to AST expression spans).
class SimpleUnifier implements Unifier {
  const SimpleUnifier({this.maxNodes = 30000});

  final int maxNodes;

  @override
  UnifyResult? unify(
    UnifyTemplate template,
    UnifyTarget target, {
    bool exactLiterals = true,
  }) {
    final s = _State(template, target, exactLiterals, maxNodes);
    if (s.go(0, target.start)) {
      return UnifyResult(Map.of(s.holes), Map.of(s.l2p), List.of(s.diffs));
    }
    return null;
  }
}

class _State {
  _State(this.t, this.g, this.exact, this.maxNodes);

  final UnifyTemplate t;
  final UnifyTarget g;
  final bool exact;
  final int maxNodes;
  int nodes = 0;
  final Map<int, (int, int)> holes = <int, (int, int)>{};
  final Map<String, String> l2p = <String, String>{};
  final Map<String, String> p2l = <String, String>{};
  final List<LitDiff> diffs = <LitDiff>[];
  // Undo log: 'h<idx>' hole, 'l<name>' local.
  final List<String> log = <String>[];

  bool _isIdentLike(String s) {
    if (s.isEmpty) return false;
    final c = s.codeUnitAt(0);
    return c == 0x24 && localTokenRe.hasMatch(s) ||
        (c >= 0x61 && c <= 0x7a) ||
        c == 0x5f ||
        (c >= 0x41 && c <= 0x5a);
  }

  void _undo(int mark, int diffMark) {
    while (log.length > mark) {
      final e = log.removeLast();
      if (e.startsWith('h')) {
        // WHY: log entries are written only by this class, so a malformed
        // 'h<N>' entry means internal state corruption. Silently skipping it
        // would leave a stale hole binding and corrupt later unification, so
        // fail loudly.
        final hole = int.tryParse(e.substring(1));
        if (hole == null) {
          throw StateError('Malformed hole rollback log entry: "$e"');
        }
        holes.remove(hole);
      } else {
        final n = e.substring(1);
        final p = l2p.remove(n);
        if (p != null) p2l.remove(p);
      }
    }
    if (diffs.length > diffMark) diffs.removeRange(diffMark, diffs.length);
  }

  bool _litEq(int ui, int pi) {
    final ut = t.tokens[ui];
    final pt = g.text[pi];
    if (!isLiteralText(pt)) return false;
    if (abstractOf(ut) != abstractOf(pt)) return false;
    final uv = t.lits[ui] ?? ut;
    final pv = g.lit[pi] ?? pt;
    if (uv == pv) return true;
    // Interpolated strings: accept equal shapes (variable identity is checked
    // by the round-trip proof, which never lets such a match become `safe` alone).
    if (uv.startsWith('i:') &&
        pv.startsWith('i:') &&
        interpShape(uv) == interpShape(pv)) return true;
    if (exact) return false;
    diffs.add(LitDiff(ui, pi, uv, pv));
    return true;
  }

  bool go(int ui0, int pi0) {
    var ui = ui0;
    var pi = pi0;
    final uEnd = t.tokens.length;
    final pEnd = g.end;
    if (++nodes > maxNodes) return false;
    while (ui < uEnd) {
      final ut = t.tokens[ui];
      final h = t.holeOfToken[ui];
      if (h >= 0) {
        final bound = holes[h];
        if (bound != null) {
          final len = bound.$2 - bound.$1;
          if (pi + len > pEnd) return false;
          for (var k = 0; k < len; k++) {
            if (g.text[bound.$1 + k] != g.text[pi + k]) return false;
            if (g.lit[bound.$1 + k] != g.lit[pi + k]) return false;
          }
          pi += len;
          ui++;
          continue;
        }
        if (pi >= pEnd) return false;
        // First occurrence: try each syntactically valid expression extent.
        final nextU = ui + 1 < uEnd ? t.tokens[ui + 1] : null;
        final nextConcrete = nextU != null &&
            t.holeOfToken[ui + 1] < 0 &&
            !localTokenRe.hasMatch(nextU) &&
            !isLiteralText(nextU) &&
            !t.typeParams.contains(nextU);
        var depth = 0;
        for (var e = pi; e < pEnd; e++) {
          final tx = g.text[e];
          if (_open.contains(tx)) {
            depth++;
          } else if (_close.contains(tx)) {
            depth--;
            if (depth < 0) break;
          } else if (depth == 0 && (tx == ';' || tx == ',')) {
            break;
          }
          if (depth != 0) continue;
          final end = e + 1;
          if (nextU == null) {
            if (end != pEnd) continue;
          } else {
            if (end >= pEnd) break;
            if (nextConcrete && g.text[end] != nextU) continue;
          }
          if (!g.isExprSpan(pi, end)) continue;
          final mark = log.length;
          final dm = diffs.length;
          holes[h] = (pi, end);
          log.add('h$h');
          if (go(ui + 1, end)) return true;
          _undo(mark, dm);
          if (nodes > maxNodes) return false;
        }
        return false;
      }
      if (pi >= pEnd) return false;
      final pt = g.text[pi];
      if (t.typeParams.contains(ut)) {
        // Type parameter: any simple type (with optional type arguments / `?`).
        if (!_isIdentLike(pt) || pt.startsWith(r'$')) return false;
        var q = pi + 1;
        if (q < pEnd && g.text[q] == '<') {
          var d = 0;
          while (q < pEnd) {
            final x = g.text[q];
            if (x == '<') d++;
            if (x == '>') d--;
            if (x == '>>') d -= 2;
            q++;
            if (d <= 0) break;
          }
          if (d != 0) return false;
        }
        if (q < pEnd && g.text[q] == '?') q++;
        pi = q;
        ui++;
        continue;
      }
      if (localTokenRe.hasMatch(ut)) {
        // Template-internal local: bijection onto a project local declared here.
        final prev = l2p[ut];
        if (prev != null) {
          if (prev != pt) return false;
        } else {
          if (p2l.containsKey(pt)) return false;
          final localLike =
              localTokenRe.hasMatch(pt) || unrenamedNames.contains(pt);
          if (!localLike) return false;
          if (!g.isDeclInWindow(pi)) return false;
          l2p[ut] = pt;
          p2l[pt] = ut;
          log.add('l$ut');
        }
        pi++;
        ui++;
        continue;
      }
      if (isLiteralText(ut)) {
        if (!_litEq(ui, pi)) return false;
        pi++;
        ui++;
        continue;
      }
      if (ut != pt) return false;
      pi++;
      ui++;
    }
    return pi == pEnd;
  }
}
