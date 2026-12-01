/// Statement-run clone finder: seeds on consecutive statements, gap-tolerant
/// maximal extension, banded-LCS verification (plan 01 section 4.2).
library;

import 'dart:typed_data';

import '../block_extractor.dart';
import '../clone_models.dart';
import '../hashing.dart';
import 'abstraction.dart';
import 'graph.dart';
import 'interest.dart';
import 'options.dart';
import 'verify.dart';

class _L {
  _L(this.unit, this.sl, this.codes, this.toks);
  final FileUnit unit;
  final StmtList sl;
  final Int32List codes; // one hash per statement
  final Int32List toks; // tokens per statement
}

class _Hit {
  _Hit(
    this.la,
    this.sa,
    this.ea,
    this.lb,
    this.sb,
    this.eb,
    this.v,
    this.exact,
  );
  final int la, sa, ea, lb, sb, eb;
  final Verdict v;
  final bool exact;
}

int _mix(int h, int v) {
  h = (h ^ v) * 0x01000193;
  h ^= h >> 15;
  return h & 0x3fffffffffff;
}

bool isTestPath(String p) =>
    p.startsWith('test/') ||
    p.contains('/test/') ||
    p.startsWith('integration_test/') ||
    p.contains('/integration_test/') ||
    p.endsWith('_test.dart');

/// Finds statement-run clone pairs and adds them to a [SimilarityGraph].
class RunFinder {
  RunFinder(
    this.files,
    this.o, {
    required this.floor,
    this.seedLen = 2,
    this.minSeedTokens = 14,
    this.postingCap = 40,
    this.maxPosting = 1500,
    this.neighbourWindow = 4,
  });

  final Map<String, FileUnit> files;
  final CloneOptions o;
  final double floor;
  final int seedLen;
  final int minSeedTokens;
  final int postingCap;
  final int maxPosting;
  final int neighbourWindow;

  /// Statement-level candidate pairs examined (for benchmarks).
  int candidatePairs = 0;

  void run(SimilarityGraph g) {
    final abs = Abstraction(
      level: o.effectiveLevel,
      ignoreLiterals: o.ignoreLiterals,
      ignoreIdentifiers: o.ignoreIdentifiers,
    );
    final seedAbs = abs.seed;
    final lists = <_L>[];
    final verCodes = <String, Int32List>{};
    final paths = files.keys.toList()..sort();
    for (final p in paths) {
      final u = files[p]!;
      if (u.stmtLists.isEmpty) continue;
      final all = seedAbs.all(u.tokens);
      if (abs.stateless) verCodes[p] = all;
      for (final sl in u.stmtLists) {
        if (sl.length > 20000) continue;
        final codes = Int32List(sl.length), toks = Int32List(sl.length);
        for (var i = 0; i < sl.length; i++) {
          var h = 7;
          for (var t = sl.tokStart[i]; t < sl.tokEnd[i]; t++) {
            h = _mix(h, all[t]);
          }
          codes[i] = h & 0x7fffffff;
          toks[i] = sl.tokEnd[i] - sl.tokStart[i];
        }
        lists.add(_L(u, sl, codes, toks));
      }
    }
    final nL = lists.length;
    if (nL == 0) return;
    // seed index: seed hash -> flat (list, pos) ids
    final base = Int32List(nL + 1);
    for (var i = 0; i < nL; i++) {
      base[i + 1] = base[i] + lists[i].codes.length;
    }
    final index = <int, List<int>>{};
    for (var li = 0; li < nL; li++) {
      final L = lists[li];
      for (var p = 0; p + seedLen <= L.codes.length; p++) {
        var tk = 0, h = 11;
        for (var q = 0; q < seedLen; q++) {
          tk += L.toks[p + q];
          h = _mix(h, L.codes[p + q]);
        }
        if (tk < minSeedTokens) continue;
        index.putIfAbsent(h, () => <int>[]).add(base[li] + p);
      }
    }
    int listOf(int gid) {
      var lo = 0, hi = nL - 1;
      while (lo < hi) {
        final mid = (lo + hi + 1) >> 1;
        if (base[mid] <= gid) {
          lo = mid;
        } else {
          hi = mid - 1;
        }
      }
      return lo;
    }

    final hits = <int, List<int>>{}; // la*nL+lb -> [pa, pb, ...]
    void pair(int x, int y) {
      var lx = listOf(x), ly = listOf(y);
      var px = x - base[lx], py = y - base[ly];
      if (lx > ly || (lx == ly && px > py)) {
        final tl = lx;
        lx = ly;
        ly = tl;
        final tp = px;
        px = py;
        py = tp;
      }
      if (lx == ly && py - px < seedLen) return;
      hits.putIfAbsent(lx * nL + ly, () => <int>[]).addAll([px, py]);
    }

    for (final post in index.values) {
      if (post.length < 2 || post.length > maxPosting) continue;
      if (post.length <= postingCap) {
        for (var a = 0; a < post.length; a++) {
          for (var b = a + 1; b < post.length; b++) {
            pair(post[a], post[b]);
          }
        }
      } else {
        // Large families: a hub (first member) plus a few neighbours.
        for (var b = 1; b < post.length; b++) {
          pair(post[0], post[b]);
        }
        for (var a = 1; a < post.length; a++) {
          for (
            var b = a + 1;
            b <= a + neighbourWindow && b < post.length;
            b++
          ) {
            pair(post[a], post[b]);
          }
        }
      }
    }
    index.clear();

    final found = <_Hit>[];
    final keys = hits.keys.toList()..sort();
    candidatePairs = keys.length;
    final maxGap = o.maxGap < 40 ? 40 : o.maxGap;
    for (final key in keys) {
      final la = key ~/ nL, lb = key % nL;
      final A = lists[la], B = lists[lb];
      final hl = hits[key]!;
      final pairs =
          <(int, int)>[
            for (var i = 0; i < hl.length; i += 2) (hl[i], hl[i + 1]),
          ]..sort((x, y) {
            final d = x.$1.compareTo(y.$1);
            return d != 0 ? d : x.$2.compareTo(y.$2);
          });
      final accepted = <List<int>>[];
      for (final (pa, pb) in pairs) {
        var inside = false;
        for (final r in accepted) {
          if (pa >= r[0] && pa < r[1] && pb >= r[2] && pb < r[3]) {
            inside = true;
            break;
          }
        }
        if (inside) continue;
        final r = _extend(A, B, pa, pb, la == lb);
        if (r == null) continue;
        accepted.add(r);
        final hit = _verify(la, lb, A, B, r, abs, verCodes, maxGap);
        if (hit != null) found.add(hit);
      }
    }
    hits.clear();
    _emit(g, lists, found);
  }

  // ---- extension ----------------------------------------------------------

  bool _confirm(
    Int32List ca,
    int x,
    int la,
    Int32List cb,
    int y,
    int lb,
    int dir,
  ) {
    if (x < 0 || x >= la || y < 0 || y >= lb || ca[x] != cb[y]) return false;
    final nx = x + dir, ny = y + dir;
    if (nx < 0 || nx >= la || ny < 0 || ny >= lb) return true;
    return ca[nx] == cb[ny];
  }

  /// Extends from (x, y) in direction [dir]; returns the last matched
  /// (a, b, count) or null when nothing matched.
  (int, int, int) _walk(
    Int32List ca,
    int la,
    Int32List cb,
    int lb,
    int x,
    int y,
    int dir,
  ) {
    final g = o.maxStmtGap;
    var lastA = x - dir, lastB = y - dir, matched = 0;
    var ia = x, ib = y;
    while (ia >= 0 && ia < la && ib >= 0 && ib < lb) {
      if (ca[ia] == cb[ib]) {
        lastA = ia;
        lastB = ib;
        matched++;
        ia += dir;
        ib += dir;
        continue;
      }
      var ok = false;
      for (var tot = 1; tot <= 2 * g && !ok; tot++) {
        final order = <int>[];
        if (tot.isEven && tot ~/ 2 <= g) order.add(tot ~/ 2);
        for (var ga = 0; ga <= tot; ga++) {
          if (!(tot.isEven && ga == tot ~/ 2)) order.add(ga);
        }
        for (final ga in order) {
          final gb = tot - ga;
          if (ga > g || gb > g) continue;
          if (_confirm(ca, ia + dir * ga, la, cb, ib + dir * gb, lb, dir)) {
            ia += dir * ga;
            ib += dir * gb;
            ok = true;
            break;
          }
        }
      }
      if (!ok) break;
    }
    return (lastA, lastB, matched);
  }

  /// [sa, ea, sb, eb, matched] of the maximal run around the seed, or null.
  List<int>? _extend(_L A, _L B, int pa, int pb, bool same) {
    final ca = A.codes, cb = B.codes;
    final la = ca.length, lb = cb.length;
    final fwd = _walk(ca, la, cb, lb, pa, pb, 1);
    final bwd = _walk(ca, la, cb, lb, pa - 1, pb - 1, -1);
    final ea = fwd.$1 + 1, eb = fwd.$2 + 1;
    final sa = bwd.$3 > 0 ? bwd.$1 : pa;
    final sb = bwd.$3 > 0 ? bwd.$2 : pb;
    final matched = fwd.$3 + bwd.$3;
    final na = ea - sa, nb = eb - sb;
    final mn = na < nb ? na : nb, mx = na < nb ? nb : na;
    if (mn < o.minStatements) return null;
    if (matched < 0.7 * mx) return null;
    if (same && ea > sb) return null;
    return [sa, ea, sb, eb, matched];
  }

  _Hit? _verify(
    int la,
    int lb,
    _L A,
    _L B,
    List<int> r,
    Abstraction abs,
    Map<String, Int32List> verCodes,
    int maxGap,
  ) {
    final sa = r[0], ea = r[1], sb = r[2], eb = r[3];
    final a0 = A.sl.tokStart[sa], a1 = A.sl.tokEnd[ea - 1];
    final b0 = B.sl.tokStart[sb], b1 = B.sl.tokEnd[eb - 1];
    if (a1 <= a0 || b1 <= b0) return null;
    final exactShape = (ea - sa) == (eb - sb) && r[4] == (ea - sa);
    if (exactShape && abs.stateless) {
      // every statement matched at a stateless level => identical streams
      return _Hit(la, sa, ea, lb, sb, eb, const Verdict(1.0, 0, 0), true);
    }
    Int32List ca, cb;
    int x0 = a0, x1 = a1, y0 = b0, y1 = b1;
    if (abs.stateless) {
      ca = verCodes[A.unit.path]!;
      cb = verCodes[B.unit.path]!;
    } else {
      ca = abs.slice(A.unit.tokens, a0, a1);
      cb = abs.slice(B.unit.tokens, b0, b1);
      x0 = 0;
      x1 = ca.length;
      y0 = 0;
      y1 = cb.length;
    }
    final mn = (x1 - x0) < (y1 - y0) ? x1 - x0 : y1 - y0;
    if (mn < o.minTokens && !(exactShape)) return null;
    final v = verifyPair(
      ca,
      x0,
      x1,
      cb,
      y0,
      y1,
      o,
      floor: floor,
      maxGap: maxGap,
    );
    if (v == null) return null;
    return _Hit(la, sa, ea, lb, sb, eb, v, v.s >= 0.9999 && v.edits == 0);
  }

  // ---- node canonicalisation + edges --------------------------------------

  void _emit(SimilarityGraph g, List<_L> lists, List<_Hit> found) {
    if (found.isEmpty) return;
    // intervals per list
    final per = <int, List<(int, int)>>{};
    for (final h in found) {
      per.putIfAbsent(h.la, () => []).add((h.sa, h.ea));
      per.putIfAbsent(h.lb, () => []).add((h.sb, h.eb));
    }
    final merged = <int, List<(int, int)>>{};
    final nodeOf = <int, List<int>>{}; // list -> node id per merged interval
    final lkeys = per.keys.toList()..sort();
    for (final li in lkeys) {
      final iv = per[li]!
        ..sort((a, b) {
          final d = a.$1.compareTo(b.$1);
          return d != 0 ? d : a.$2.compareTo(b.$2);
        });
      final out = <(int, int)>[];
      var cur = iv.first;
      for (final x in iv.skip(1)) {
        final ov = (cur.$2 < x.$2 ? cur.$2 : x.$2) - x.$1;
        final lenMin = (cur.$2 - cur.$1) < (x.$2 - x.$1)
            ? cur.$2 - cur.$1
            : x.$2 - x.$1;
        if (ov > 0 && ov >= 0.5 * lenMin) {
          cur = (cur.$1, cur.$2 > x.$2 ? cur.$2 : x.$2);
        } else {
          out.add(cur);
          cur = x;
        }
      }
      out.add(cur);
      merged[li] = out;
      final L = lists[li];
      final ids = <int>[];
      for (final (s, e) in out) {
        final u = L.unit;
        final ts = L.sl.tokStart[s], te = L.sl.tokEnd[e - 1];
        final off = L.sl.offset[s], end = L.sl.end[e - 1];
        final b = CloneBlock(
          file: u.path,
          kind: BlockKind.statements,
          tokStart: ts,
          tokEnd: te,
          offset: off,
          end: end,
          range: u.rangeOf(off, end),
          statementCount: e - s,
          blockId: L.sl.blockId,
          windowStart: s,
          enclosingName: L.sl.enclosingName,
        );
        final h = hashSlice(u.tokens, ts, te);
        b.exactHash = h.exact;
        b.structHash = h.struct;
        ids.add(
          g.addNode(
            GraphNode(
              b,
              te - ts,
              interest: interestOf(u.tokens, ts, te),
              isTest: isTestPath(u.path),
            ),
          ),
        );
      }
      nodeOf[li] = ids;
    }
    int locate(int li, int s, int e) {
      final iv = merged[li]!;
      var best = 0, bestOv = -1;
      for (var i = 0; i < iv.length; i++) {
        final ov =
            (iv[i].$2 < e ? iv[i].$2 : e) - (iv[i].$1 > s ? iv[i].$1 : s);
        if (ov > bestOv) {
          bestOv = ov;
          best = i;
        }
      }
      return nodeOf[li]![best];
    }

    final best = <int, GraphEdge>{};
    for (final h in found) {
      final u = locate(h.la, h.sa, h.ea), v = locate(h.lb, h.sb, h.eb);
      if (u == v) continue;
      final a = u < v ? u : v, b = u < v ? v : u;
      final key = a * g.nodes.length + b;
      final old = best[key];
      if (old == null || h.v.s > old.s) {
        best[key] = GraphEdge(
          a,
          b,
          h.v.s,
          h.v.edits,
          h.v.maxInsert,
          exact: h.exact,
        );
      }
    }
    final ks = best.keys.toList()..sort();
    for (final k in ks) {
      g.addEdge(best[k]!);
    }
  }
}
