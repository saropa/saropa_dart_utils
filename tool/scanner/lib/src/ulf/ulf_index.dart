/// Hash -> occurrences index (one open-addressing table per level) and the
/// queries built on it: stats, lookup, dupes, libmatch.
library;

import 'dart:io';
import 'dart:typed_data';

import 'node_table.dart';
import 'ulf_corpus.dart';
import 'ulf_hasher.dart';

const List<String> kLevelNames = <String>['L0', 'L1', 'L2', 'L3'];

/// Bucket structure for one level: chains threaded through `next` (no per-bucket lists).
class LevelIndex {
  LevelIndex(this.table, this.level) {
    final n = table.length;
    var cap = 16;
    while (cap < n * 2) {
      cap <<= 1;
    }
    final tab = Int32List(cap);
    final mask = cap - 1;
    slotOf = Int32List(n);
    head = Int32List(n);
    count = Int32List(n);
    next = Int32List(n);
    rep = Int32List(n);
    var b = 0;
    for (var i = 0; i < n; i++) {
      final lo = table.lo(i, level);
      final hi = table.hi(i, level);
      var s = (lo ^ (hi >>> 11)) & mask;
      while (true) {
        final e = tab[s] - 1;
        if (e < 0) {
          tab[s] = b + 1;
          rep[b] = i;
          head[b] = i;
          next[i] = -1;
          count[b] = 1;
          slotOf[i] = b;
          b++;
          break;
        }
        final r = rep[e];
        if (table.lo(r, level) == lo && table.hi(r, level) == hi) {
          next[i] = head[e];
          head[e] = i;
          count[e]++;
          slotOf[i] = e;
          break;
        }
        s = (s + 1) & mask;
      }
    }
    buckets = b;
    _tab = tab;
    _mask = mask;
  }

  final NodeTable table;
  final int level;
  late final Int32List slotOf, head, count, next, rep;
  late final int buckets;
  late final Int32List _tab;
  late final int _mask;

  /// Bucket id for an arbitrary hash or -1.
  int find(int lo, int hi) {
    var s = (lo ^ (hi >>> 11)) & _mask;
    while (true) {
      final e = _tab[s] - 1;
      if (e < 0) return -1;
      final r = rep[e];
      if (table.lo(r, level) == lo && table.hi(r, level) == hi) return e;
      s = (s + 1) & _mask;
    }
  }

  Iterable<int> members(int bucket) sync* {
    var i = head[bucket];
    while (i >= 0) {
      yield i;
      i = next[i];
    }
  }

  int get bytes => slotOf.lengthInBytes * 5 + _tab.lengthInBytes;
}

class UlfIndex {
  UlfIndex(this.corpus) {
    final sw = Stopwatch()..start();
    for (var l = 0; l < kLevels; l++) {
      levels.add(LevelIndex(corpus.table, l));
    }
    buildMs = sw.elapsedMilliseconds;
  }
  final UlfCorpus corpus;
  final List<LevelIndex> levels = <LevelIndex>[];
  late final int buildMs;
  NodeTable get table => corpus.table;

  // ------------------------------------------------------------------ stats
  String stats({String? title}) {
    final sb = StringBuffer();
    final n = table.length;
    var lib = 0, win = 0;
    for (var i = 0; i < n; i++) {
      if (table.isLib(i)) lib++;
      if (table.kind[i] == kKindSeq) win++;
    }
    sb.writeln(
      '${title ?? 'ULF index'}: files=${corpus.files.length} lines=${corpus.totalLines} '
      'nodes=$n (lib=$lib project=${n - lib}, seq-windows=$win) parseFail=${corpus.parseFailures}',
    );
    sb.writeln(
      'time: parse=${corpus.parseWatch.elapsedMilliseconds}ms hash=${corpus.hashWatch.elapsedMilliseconds}ms '
      'index=${buildMs}ms | table=${(table.bytes / 1048576).toStringAsFixed(1)}MB '
      'index=${(levels.fold<int>(0, (a, l) => a + l.bytes) / 1048576).toStringAsFixed(1)}MB '
      'rss=${(ProcessInfo.currentRss / 1048576).toStringAsFixed(0)}MB maxRss=${(ProcessInfo.maxRss / 1048576).toStringAsFixed(0)}MB',
    );
    sb.writeln(
      'hasher: maxDepth=${corpus.hasher.maxDepthSeen} astVisits=${corpus.hasher.visited} '
      'fvMergeSteps=${corpus.hasher.fvMergeSteps} (per node ${(corpus.hasher.fvMergeSteps / (n == 0 ? 1 : n)).toStringAsFixed(2)})',
    );
    sb.writeln(
      'level  nodes   distinct  dedup(distinct/nodes)  singletons  inRepeated  buckets: 2 | 3-4 | 5-8 | 9-16 | 17+  maxBucket',
    );
    for (var l = 0; l < kLevels; l++) {
      final li = levels[l];
      var single = 0, rep = 0, mx = 0;
      final h = <int>[0, 0, 0, 0, 0];
      for (var b = 0; b < li.buckets; b++) {
        final c = li.count[b];
        if (c > mx) mx = c;
        if (c == 1) {
          single++;
          continue;
        }
        rep += c;
        h[c == 2
            ? 0
            : c <= 4
                ? 1
                : c <= 8
                    ? 2
                    : c <= 16
                        ? 3
                        : 4]++;
      }
      sb.writeln(
        '${kLevelNames[l]}   ${n.toString().padLeft(8)} ${li.buckets.toString().padLeft(8)}   '
        '${(li.buckets / (n == 0 ? 1 : n)).toStringAsFixed(3)}                  '
        '${single.toString().padLeft(8)} ${rep.toString().padLeft(8)}     ${h.join(' | ')}  $mx',
      );
    }
    return sb.toString();
  }

  // ------------------------------------------------------------------ lookup
  /// Nodes whose first line is [line] in a file ending with [fileSuffix], plus their subtree.
  String lookup(String fileSuffix, int line, {int maxOcc = 4}) {
    final sb = StringBuffer();
    final f = corpus.files.indexWhere((x) => x.path.endsWith(fileSuffix));
    if (f < 0) return 'no indexed file ends with $fileSuffix\n';
    final uf = corpus.files[f];
    final roots = <int>[];
    for (var i = uf.nodeFrom; i < uf.nodeTo; i++) {
      final l0 = uf.lineOf(table.start[i]);
      if (l0 == line) {
        // only the outermost node(s) starting on that line: skip if parent also starts on that line
        final p = table.parent[i];
        if (p >= 0 &&
            uf.lineOf(table.start[p]) == line &&
            table.kind[i] != kKindSeq) continue;
        roots.add(i);
      }
    }
    if (roots.isEmpty) return 'no node starts at $fileSuffix:$line\n';
    // children map
    final children = <int, List<int>>{};
    for (var i = uf.nodeFrom; i < uf.nodeTo; i++) {
      final p = table.parent[i];
      if (p >= 0) (children[p] ??= <int>[]).add(i);
    }
    void dump(int n, int ind) {
      final pad = '  ' * ind;
      final hs = <String>[];
      for (var l = 0; l < kLevels; l++) {
        final h = (table.lo(n, l) >>> 32).toRadixString(16).padLeft(8, '0');
        final c = levels[l].count[levels[l].slotOf[n]];
        hs.add('${kLevelNames[l]}:$h x$c');
      }
      sb.writeln(
        '$pad${corpus.hasher.kindName(table.kind[n])} L${uf.lineOf(table.start[n])}-${uf.lineOf(table.end[n])} '
        'tok=${table.tokens[n]}${table.isLib(n) ? ' [lib]' : ''}  ${hs.join('  ')}',
      );
      for (var l = 0; l < kLevels; l++) {
        final b = levels[l].slotOf[n];
        if (levels[l].count[b] < 2) continue;
        var shown = 0;
        for (final o in levels[l].members(b)) {
          if (o == n) continue;
          if (shown++ >= maxOcc) {
            sb.writeln(
              '$pad    ${kLevelNames[l]}   ... +${levels[l].count[b] - 1 - maxOcc} more',
            );
            break;
          }
          sb.writeln(
            '$pad    ${kLevelNames[l]} = ${corpus.where(o)}${table.isLib(o) ? ' [lib]' : ''}',
          );
        }
      }
      final fvs = holes(n);
      if (fvs.isNotEmpty)
        sb.writeln(
          '$pad    holes: ${fvs.map((h) => '${h.$1}@${h.$2}').join(', ')}',
        );
      for (final c in (children[n] ?? const <int>[]).reversed) {
        if (table.tokens[c] < 2) continue;
        dump(c, ind + 1);
      }
    }

    for (final r in roots) {
      dump(r, 0);
    }
    return sb.toString();
  }

  /// Hole bindings of [node]: (variable name, source offset of first occurrence).
  List<(String, int)> holes(int node) {
    final off = table.fvOff[node];
    if (off < 0) return const <(String, int)>[];
    final out = <(String, int)>[];
    final c = table.fvCnt[node];
    for (var i = 0; i < c; i++) {
      final id = table.fvPool[off + 2 * i];
      out.add((corpus.hasher.nameOf(id), table.fvPool[off + 2 * i + 1] >> 2));
    }
    return out;
  }

  // ------------------------------------------------------------------ dupes
  /// Maximal repeated subtrees at [level] among project nodes (or all with [includeLib]).
  List<DupeGroup> dupes(
    int level, {
    int minTokens = 12,
    bool includeLib = false,
    bool maximalOnly = true,
  }) {
    final li = levels[level];
    bool use(int i) => (includeLib || !table.isLib(i));
    final n = table.length;
    // project counts per bucket
    final pc = Int32List(li.buckets);
    for (var i = 0; i < n; i++) {
      if (use(i) && table.tokens[i] >= minTokens) pc[li.slotOf[i]]++;
    }
    final groups = <DupeGroup>[];
    for (var b = 0; b < li.buckets; b++) {
      if (pc[b] < 2) continue;
      var occ = <int>[];
      for (final o in li.members(b)) {
        if (use(o) && table.tokens[o] >= minTokens) occ.add(o);
      }
      // drop overlapping occurrences (same file nested/identical ranges)
      occ.sort((a, c) {
        final fa = table.file[a], fc = table.file[c];
        if (fa != fc) return fa.compareTo(fc);
        final sa = table.start[a], sc = table.start[c];
        if (sa != sc) return sa.compareTo(sc);
        return table.end[c].compareTo(table.end[a]);
      });
      final kept = <int>[];
      var lastF = -1, lastEnd = -1;
      for (final o in occ) {
        if (table.file[o] == lastF && table.start[o] < lastEnd) continue;
        kept.add(o);
        lastF = table.file[o];
        lastEnd = table.end[o];
      }
      if (kept.length < 2) continue;
      var explained = false;
      if (maximalOnly) {
        int common(int Function(int) par) {
          var cb = -2;
          for (final o in kept) {
            final p = par(o);
            if (p < 0) return -1;
            final pb = li.slotOf[p];
            if (pc[pb] < 2) return -1;
            if (cb == -2) {
              cb = pb;
            } else if (cb != pb) {
              return -1;
            }
          }
          return cb;
        }

        explained = common((o) => table.parent[o]) >= 0;
        if (!explained && table.kind[kept.first] == kKindSeq) {
          explained = common((o) => table.parent2[o]) >= 0;
        }
      }
      if (explained) continue;
      groups.add(DupeGroup(level, kept, table.tokens[kept.first]));
    }
    groups.sort((a, b) => b.score.compareTo(a.score));
    return groups;
  }

  // ------------------------------------------------------------------ libmatch
  static const Set<String> _noiseNames = <String>{
    'toString',
    'hashCode',
    '==',
    'noSuchMethod',
    'build',
  };
  static const Set<String> _noiseKinds = <String>{
    'StringInterpolation',
    'AdjacentStrings',
    'SimpleStringLiteral',
    'ListLiteral',
    'SetOrMapLiteral',
    'RecordLiteral',
  };

  /// True when every hole of the library node is a parameter or `this`
  /// (no hidden dependence on instance fields / top-level state).
  bool _stateless(UlfMember m, int libNode) {
    for (final h in holes(libNode)) {
      if (h.$1 != 'this' && !m.params.contains(h.$1)) return false;
    }
    return true;
  }

  /// Project nodes whose hash at [level] equals the body of a *callable* library
  /// member (public extension/static/top-level member, stateless unless
  /// [allowStateful]). [dropped] receives counts of filtered candidates.
  List<LibMatch> libmatch(
    int level, {
    int minTokens = 8,
    bool allowStateful = false,
    Map<String, int>? dropped,
  }) {
    final li = levels[level];
    final out = <LibMatch>[];
    final seen = <int>{};
    void drop(String why) =>
        dropped?.update(why, (v) => v + 1, ifAbsent: () => 1);
    for (final m in corpus.hasher.members) {
      if (m.name.startsWith('_') || _noiseNames.contains(m.name)) continue;
      if (!(m.isStatic || m.isExtension)) continue;
      final refs = <int>{m.bodyNode, m.retNode, m.seqNode}..remove(-1);
      for (final r in refs) {
        if (table.tokens[r] < minTokens) continue;
        if (_noiseKinds.contains(corpus.hasher.kindName(table.kind[r])))
          continue;
        final b = li.slotOf[r];
        if (li.count[b] < 2) continue;
        if (!allowStateful && !_stateless(m, r)) {
          drop('stateful member body');
          continue;
        }
        for (final o in li.members(b)) {
          if (table.isLib(o)) continue;
          if (table.tokens[o] < minTokens) continue;
          if (!seen.add(o * 100003 + m.hashCode)) continue;
          out.add(LibMatch(level, o, m, r));
        }
      }
    }
    return out;
  }

  /// Keeps only outermost matches: drops a match nested in an ancestor that also matched some member.
  List<LibMatch> maximalOnly(List<LibMatch> ms) {
    final nodes = <int>{for (final m in ms) m.projNode};
    bool nested(int n) {
      for (var p = table.parent[n]; p >= 0; p = table.parent[p]) {
        if (nodes.contains(p)) return true;
      }
      return false;
    }

    return <LibMatch>[
      for (final m in ms)
        if (!nested(m.projNode)) m,
    ];
  }

  /// Hole binding text for a match: lib hole name -> project variable.
  List<(String, String)> bindings(LibMatch m) {
    final lib = holes(m.libNode);
    final pr = holes(m.projNode);
    final out = <(String, String)>[];
    for (var i = 0; i < lib.length && i < pr.length; i++) {
      out.add((lib[i].$1, pr[i].$1));
    }
    return out;
  }

  /// Proposed call for [m], e.g. `x.padLeftTo(n)` or `Util.f(a, b)`.
  String proposeCall(LibMatch m) {
    final b = bindings(m);
    final map = <String, String>{for (final e in b) e.$1: e.$2};
    final mem = m.member;
    final args = <String>[
      for (final p in mem.params)
        if (map.containsKey(p)) map[p]! else '<$p unused>',
    ];
    final extra = <String>[
      for (final e in b)
        if (e.$1 != 'this' && !mem.params.contains(e.$1)) '${e.$1}:=${e.$2}',
    ];
    String call;
    if (mem.isExtension && !mem.isStatic) {
      final recv = map['this'] ?? '<recv>';
      call = '$recv.${mem.name}(${args.join(', ')})';
    } else {
      call =
          '${mem.owner.isEmpty ? '' : '${mem.owner}.'}${mem.name}(${args.join(', ')})';
    }
    return extra.isEmpty ? call : '$call  [free: ${extra.join(', ')}]';
  }
}

class DupeGroup {
  DupeGroup(this.level, this.occ, this.tokens);
  final int level;
  final List<int> occ;
  final int tokens;
  int get score => tokens * (occ.length - 1);
}

class LibMatch {
  LibMatch(this.level, this.projNode, this.member, this.libNode);
  final int level;
  final int projNode;
  final UlfMember member;
  final int libNode;
}
