/// Library clone matching: finds project code that (nearly) copies a util
/// implementation and derives the exact call that replaces it.
library;

import '../verify/exec_sandbox.dart' show isAllowedImportUri;

import 'dart:convert';

import 'package:crypto/crypto.dart' show sha1;

// Sorted: parent-relative imports precede sibling imports.
import '../models.dart'
    show
        composeWhyMessage; // "Why:" message format shared with catalog findings
import '../round_to.dart'; // roundTo: tryParse-based rounding (replaces double.parse)
import 'call_builder.dart';
import 'options.dart';
import 'project_unit.dart';
import 'roundtrip.dart';
import 'tokens.dart';
import 'unifier.dart';
import 'util_index.dart';
import 'util_model.dart';

/// How a window relates to the util.
enum MatchTier { near, literal, exact }

/// One accepted match (before JSON conversion).
class LibFinding {
  LibFinding({
    required this.member,
    required this.rel,
    required this.tier,
    required this.similarity,
    required this.safety,
    required this.confidence,
    required this.message,
    required this.snippet,
    required this.hash,
    required this.startOffset,
    required this.endOffset,
    required this.startLine,
    required this.startCol,
    required this.endLine,
    required this.endCol,
    this.replacement,
    this.diverges = false,
    this.proof = '',
    this.bindings = const <String, String>{},
    this.diffs = const <String>[],
    this.corroboratedBy,
    this.windowTokens = 0,
    this.windowKind = WinKind.expr,
  });

  final UtilMember member;
  final String rel;
  final MatchTier tier;
  final double similarity;

  /// `safe` or `review` (a fix-less divergence lead is `review`).
  final String safety;
  final double confidence;
  final String message;
  final String snippet;
  final String hash;
  final int startOffset;
  final int endOffset;
  final int startLine;
  final int startCol;
  final int endLine;
  final int endCol;

  /// Text that replaces `[startOffset, endOffset)`; null when no fix is offered.
  final String? replacement;
  final bool diverges;

  /// `ok` or why the round-trip proof was not established.
  final String proof;

  /// Parameter name -> project expression text.
  final Map<String, String> bindings;
  final List<String> diffs;
  String? corroboratedBy;
  final int windowTokens;
  final WinKind windowKind;

  String get ruleId => diverges ? '${member.ruleId}.diverges' : member.ruleId;

  /// Reason to act on this match. Library-copy rules have no catalog entry
  /// to hold a `why`, so the reason comes from the match tier: every finding
  /// must say why it matters, not only what to type instead.
  String get why => libMatchWhy(tier);

  /// Contract Finding JSON (kind `replaceable`) plus a `libmatch` evidence map.
  Map<String, dynamic> toJson() => <String, dynamic>{
        'kind': 'replaceable',
        'ruleId': ruleId,
        'file': rel,
        'range': <String, dynamic>{
          'startLine': startLine,
          'startCol': startCol,
          'endLine': endLine,
          'endCol': endCol,
        },
        'severity': diverges ? 'warning' : 'info',
        // Same "<headline> Why: <why>" shape as catalog findings; [message]
        // itself stays the bare headline for callers that inspect it.
        'message': composeWhyMessage(message, why),
        'why': why,
        'snippet': snippet,
        'hash': hash,
        'fix': replacement == null
            ? null
            : <String, dynamic>{
                'safety': safety,
                'edits': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'file': rel,
                    'range': <String, dynamic>{
                      'startLine': startLine,
                      'startCol': startCol,
                      'endLine': endLine,
                      'endCol': endCol,
                    },
                    'newText': replacement,
                  },
                ],
                // A hostile index must not inject imports: only allow-listed URIs reach a fix.
                'addImports': <String>[
                  if (isAllowedImportUri(member.importUri)) member.importUri,
                ],
                'importSymbols': <String>[
                  member.container.isEmpty ? member.name : member.container,
                ],
              },
        'related': const <Map<String, dynamic>>[],
        'confidence': roundTo(confidence, 3),
        'libmatch': <String, dynamic>{
          'util': member.qualified,
          'memberId': member.id,
          'utilFile': 'lib/${member.file}',
          'tier': tier.name,
          'similarity': roundTo(similarity, 3),
          'proof': proof,
          'windowKind': windowKind.name,
          'tokens': windowTokens,
          if (bindings.isNotEmpty) 'bindings': bindings,
          if (diffs.isNotEmpty) 'diffs': diffs,
          if (corroboratedBy != null) 'corroboratedBy': corroboratedBy,
        },
      };
}

/// The `why` of a library-copy finding of [tier].
///
/// exact: the code IS the util, so the only question is maintenance.
/// literal: the copy differs by a constant, which is either a bug or a reason
/// the util does not fit. near: the differences are where copies usually lose
/// the util's edge-case handling.
String libMatchWhy(MatchTier tier) => switch (tier) {
      MatchTier.exact =>
        'A private copy drifts: fixes and edge-case handling added to the shared, '
            'tested util never reach it.',
      MatchTier.literal =>
        'If the differing literal is accidental, this copy silently disagrees with '
            'the tested util; if it is intended, the util call does not fit here.',
      MatchTier.near =>
        'The listed differences may be edge cases the tested util handles and this '
            'version does not.',
    };

/// A candidate that was found but rejected (kept for `--include-unproven`
/// diagnostics, tests and the explain output).
class LibReject {
  const LibReject(this.rel, this.memberId, this.line, this.reason);
  final String rel;
  final String memberId;
  final int line;
  final String reason;
}

class LibMatchStats {
  int files = 0;
  int filesWithCandidates = 0;
  int unifyCalls = 0;
  int ulfRegions = 0;
  int flutterSuppressed = 0;

  /// Candidates dropped because the code defines the util (own helper / own package).
  int selfSkipped = 0;
  final Map<String, int> rejected = <String, int>{};
}

class FileMatchResult {
  FileMatchResult(this.findings, this.rejects);
  final List<LibFinding> findings;
  final List<LibReject> rejects;
}

class _Cand {
  _Cand(
    this.mi,
    this.win,
    this.tier,
    this.similarity, {
    this.ur,
    this.aln,
    this.nearBind,
  });
  final int mi;
  final Win win;
  final MatchTier tier;
  final double similarity;
  final UnifyResult? ur;
  final Alignment? aln;

  /// Near-miss: hole index -> project token index (null = not fully bound).
  final Map<int, int>? nearBind;
}

const Set<String> _keywords = <String>{
  'return',
  'if',
  'else',
  'for',
  'while',
  'do',
  'switch',
  'case',
  'break',
  'continue',
  'final',
  'var',
  'const',
  'new',
  'in',
  'is',
  'as',
  'try',
  'catch',
  'throw',
  'null',
  'true',
  'false',
  'await',
  'async',
  'yield',
};

bool _holeLike(String t) {
  if (t.isEmpty) return false;
  if (t == 'INT' || t == 'DBL' || t == 'STR' || t == 'STRI' || t == r'$L')
    return true;
  final c = t.codeUnitAt(0);
  final ident =
      (c >= 0x61 && c <= 0x7a) || (c >= 0x41 && c <= 0x5a) || c == 0x5f;
  return ident && !_keywords.contains(t);
}

class LibMatcher {
  LibMatcher(
    this.index, {
    this.options = const LibMatchOptions(),
    this.unifier = const SimpleUnifier(),
    this.projectPackage,
  });

  /// `name:` of the scanned project's pubspec. A project must not be told to use a util that its own
  /// `lib/` defines (the util package itself, or a package that ships the same member).
  final String? projectPackage;

  final UtilIndex index;
  final LibMatchOptions options;

  /// Swap point for a stronger anti-unifier (see WIRING.md).
  final Unifier unifier;
  final LibMatchStats stats = LibMatchStats();

  /// Matches one project file. [rel] is the `/` separated path under the scan root.
  FileMatchResult matchSource(String rel, String source) {
    stats.files++;
    final pu = ProjectUnit.build(
      rel,
      source,
      maxRunStatements: options.maxRunStatements,
    );
    if (pu == null)
      return FileMatchResult(const <LibFinding>[], const <LibReject>[]);
    final k = options.gramK;
    final cands = <_Cand>[];
    final rejects = <LibReject>[];
    final seen = <String>{};
    final mode = options.candidates;
    if (mode != CandidateMode.ulf) _kgramCandidates(pu, k, cands, seen);
    if (mode != CandidateMode.kgram)
      _ulfCandidates(pu, rel, source, cands, seen);
    if (cands.isEmpty) return FileMatchResult(const <LibFinding>[], rejects);
    stats.filesWithCandidates++;

    // Greedy overlap resolution: best tier, similarity, then larger window.
    cands.sort((a, b) {
      final t = b.tier.index.compareTo(a.tier.index);
      if (t != 0) return t;
      final s = b.similarity.compareTo(a.similarity);
      if (s != 0) return s;
      final w = (b.win.e - b.win.s).compareTo(a.win.e - a.win.s);
      return w != 0
          ? w
          : index.members[a.mi].id.compareTo(index.members[b.mi].id);
    });
    final taken = <(int, int)>[];
    final out = <LibFinding>[];
    for (final c in cands) {
      final s = c.win.s;
      final e = c.win.e;
      if (taken.any((t) => s < t.$2 && t.$1 < e)) continue;
      final f = _finalize(pu, c, rejects);
      if (f == null) continue;
      taken.add((s, e));
      out.add(f);
    }
    out.sort((a, b) => a.startOffset.compareTo(b.startOffset));
    return FileMatchResult(out, rejects);
  }

  /// Original retrieval: anchor k-gram voting -> candidate regions -> windows.
  void _kgramCandidates(
    ProjectUnit pu,
    int k,
    List<_Cand> cands,
    Set<String> seen,
  ) {
    final grams = gramHashes(pu.l3, k);
    final inv = index.inverted(options);
    final positions = <int, List<int>>{};
    for (var i = 0; i < grams.length; i++) {
      final list = inv[grams[i]];
      if (list == null) continue;
      for (final m in list) {
        (positions[m] ??= <int>[]).add(i);
      }
    }
    for (final e in positions.entries) {
      final mi = e.key;
      final m = index.members[mi];
      if (m.deprecated && !options.allowDeprecated) continue;
      final skipFlutter = m.flutter && !options.allowFlutter;
      final anchors = index.anchors(options, mi);
      if (anchors < 2) continue;
      final tlen = m.tokens.length;
      final info = index.informative(mi);
      if (!(info >= 2 || tlen >= 16)) continue;
      final need = (anchors * options.anchorHitRatio).ceil().clamp(2, anchors);
      final pos = e.value..sort();
      final tl = m.tokens.length;
      final maxGap = (tl * 1.5).round() + 30;
      var from = 0;
      for (var i = 1; i <= pos.length; i++) {
        if (i == pos.length || pos[i] - pos[i - 1] > maxGap) {
          final cluster = pos.sublist(from, i);
          from = i;
          final distinct = <int>{for (final p in cluster) grams[p]};
          if (distinct.length < need) continue;
          if (skipFlutter) {
            stats.flutterSuppressed++;
            continue;
          }
          final c = _bestWindow(pu, mi, cluster, k, seen);
          if (c != null) cands.add(c);
        }
      }
    }
  }

  /// ULF retrieval: structural hash hits -> windows lying inside the hit node.
  void _ulfCandidates(
    ProjectUnit pu,
    String rel,
    String source,
    List<_Cand> cands,
    Set<String> seen,
  ) {
    final regions = index.ulf.regionsFor(
      rel,
      source,
      maxLevel: options.ulfLevels,
    );
    stats.ulfRegions += regions.length;
    // best candidate per member and region
    for (final r in regions) {
      final mi = r.member;
      final m = index.members[mi];
      if (!m.matchable || (m.deprecated && !options.allowDeprecated)) continue;
      final tlen = m.tokens.length;
      if (tlen < options.minBodyTokens) continue;
      if (!(index.informative(mi) >= 2 || tlen >= 16)) continue;
      if (m.flutter && !options.allowFlutter) {
        stats.flutterSuppressed++;
        continue;
      }
      final wins = m.bodyIsExpr ? pu.exprWins : pu.runWins;
      final span = r.endOffset - r.startOffset;
      // first window whose source start is >= region start (wins are token-sorted, offsets monotone)
      var lo = 0;
      var hi = wins.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (wins[mid].so < r.startOffset) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      _Cand? best;
      var tried = 0;
      for (var i = lo; i < wins.length && wins[i].so < r.endOffset; i++) {
        final w = wins[i];
        if (w.eo > r.endOffset || (w.eo - w.so) < span * 0.6) continue;
        if (++tried > 120) break;
        final c = _evalWindow(pu, mi, w, seen, ulf: true);
        if (c != null && (best == null || _better(c, best))) best = c;
      }
      if (best != null) cands.add(best);
    }
  }

  static bool _better(_Cand c, _Cand best) =>
      c.tier.index > best.tier.index ||
      (c.tier == best.tier && c.similarity > best.similarity) ||
      (c.tier == best.tier &&
          c.similarity == best.similarity &&
          (c.win.e - c.win.s) < (best.win.e - best.win.s));

  static int _lowerBound(List<int> a, int x) {
    var lo = 0;
    var hi = a.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (a[mid] < x) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  _Cand? _bestWindow(
    ProjectUnit pu,
    int mi,
    List<int> cluster,
    int k,
    Set<String> seen,
  ) {
    final regionS = cluster.first;
    final m = index.members[mi];
    final tl = m.tokens.length;
    final wins = m.bodyIsExpr ? pu.exprWins : pu.runWins;
    var i = ProjectUnit.firstAtOrAfter(wins, regionS - 80);
    _Cand? best;
    var tried = 0;
    final cover = (cluster.length * 0.7).ceil();
    for (; i < wins.length && wins[i].s <= regionS + 60; i++) {
      final w = wins[i];
      // The window must contain most of the evidence (anchor hits).
      final inside =
          _lowerBound(cluster, w.e - k + 1) - _lowerBound(cluster, w.s);
      if (inside < cover) continue;
      final len = w.e - w.s;
      if (len < tl * 0.5 || len > tl * 4 + 40) continue;
      if (++tried > 300) break;
      final c = _evalWindow(pu, mi, w, seen);
      if (c != null && (best == null || _better(c, best))) best = c;
    }
    return best;
  }

  /// Unify / literal-unify / near-align util [mi] against window [w]. [seen]
  /// de-duplicates (member, window) pairs reached from several providers.
  _Cand? _evalWindow(
    ProjectUnit pu,
    int mi,
    Win w,
    Set<String> seen, {
    bool ulf = false,
  }) {
    final m = index.members[mi];
    final tl = m.tokens.length;
    final len = w.e - w.s;
    if (ulf && (len < tl * 0.5 || len > tl * 4 + 40)) return null;
    if (!seen.add('$mi:${w.s}:${w.e}')) return null;
    final tmpl = index.templateOf(mi);
    final target = UnifyTarget(
      text: pu.text,
      lit: pu.lit,
      start: w.s,
      end: w.e,
      isExprSpan: pu.isExprSpan,
      isDeclInWindow: (j) => pu.isDeclIn(j, w.s, w.e),
    );
    stats.unifyCalls++;
    _Cand? c;
    if (len >= tl * 0.9) {
      final ur = unifier.unify(tmpl, target, exactLiterals: true);
      if (ur != null) {
        c = _Cand(mi, w, MatchTier.exact, 1.0, ur: ur);
      } else if (options.includeLiteralChanged &&
          tl >= options.minLiteralTokens &&
          index.informative(mi) >= 3) {
        final ur2 = unifier.unify(tmpl, target, exactLiterals: false);
        if (ur2 != null &&
            ur2.litDiffs.isNotEmpty &&
            ur2.litDiffs.length <= (tl ~/ 12 < 1 ? 1 : tl ~/ 12)) {
          final sim = 1.0 - 0.02 * ur2.litDiffs.length;
          c = _Cand(mi, w, MatchTier.literal, sim < 0.9 ? 0.9 : sim, ur: ur2);
        }
      }
    }
    if (c == null &&
        options.includeDiverges &&
        tl >= options.minNearTokens &&
        index.informative(mi) >= 3 &&
        len <= tl * 2.5 &&
        len >= tl * 0.5) {
      c = _near(pu, mi, w, tl);
    }
    return c;
  }

  _Cand? _near(ProjectUnit pu, int mi, Win w, int tl) {
    final tl3 = index.l3Of_(mi);
    final m = index.members[mi];
    final tp = m.typeParams.toSet();
    final len = w.e - w.s;
    // Pass 1: operands may match any identifier / literal.
    final loose = alignTokens(tl, len, (i, j) {
      final pj = pu.l3[w.s + j];
      final ti = tl3[i];
      if (ti == r'$H' || tp.contains(ti)) return _holeLike(pj);
      return ti == pj;
    });
    if (loose == null) return null;
    final thr = effectiveThreshold(options.similarity, tl, options.sizeC);
    if (loose.ratio(tl, len) < thr) return null;
    // Candidate bindings per hole: the project tokens it aligned with, most
    // frequent first (the guard of a util may align with an unrelated variable).
    final votes = <int, Map<String, int>>{};
    final first = <int, Map<String, int>>{};
    for (final (i, j) in loose.pairs) {
      final h = m.holeOfToken[i];
      if (h < 0) continue;
      final txt = pu.text[w.s + j];
      votes
          .putIfAbsent(h, () => <String, int>{})
          .update(txt, (v) => v + 1, ifAbsent: () => 1);
      first
          .putIfAbsent(h, () => <String, int>{})
          .putIfAbsent(txt, () => w.s + j);
    }
    final cands = <int, List<String>>{};
    for (final e in votes.entries) {
      final sorted = e.value.entries
          .where(
            (x) => pu.isExprSpan(
              first[e.key]![x.key]!,
              first[e.key]![x.key]! + 1,
            ),
          )
          .toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      if (sorted.isNotEmpty)
        cands[e.key] = <String>[for (final x in sorted.take(3)) x.key];
    }
    // Pass 2: holes must match their own binding (no accidental operand matches).
    Alignment? alignWith(Map<int, String> bt) => alignTokens(tl, len, (i, j) {
          final pj = pu.l3[w.s + j];
          final ti = tl3[i];
          final h = m.holeOfToken[i];
          if (h >= 0) {
            final b = bt[h];
            return b != null ? pu.text[w.s + j] == b : _holeLike(pj);
          }
          if (tp.contains(ti)) return _holeLike(pj);
          return ti == pj;
        });
    final bindText = <int, String>{
      for (final e in cands.entries) e.key: e.value.first,
    };
    var aln = alignWith(bindText);
    if (aln == null) return null;
    for (final e in cands.entries) {
      for (final alt in e.value.skip(1)) {
        final trial = <int, String>{...bindText, e.key: alt};
        final a2 = alignWith(trial);
        if (a2 != null && a2.lcs > aln!.lcs) {
          aln = a2;
          bindText[e.key] = alt;
        }
      }
    }
    final bind = <int, int>{
      for (final e in bindText.entries) e.key: first[e.key]![e.value]!,
    };
    final fa = aln!;
    final ratio = fa.ratio(tl, len);
    if (ratio < thr || ratio >= 0.999) return null;
    if (fa.lcs < options.minMatchedTokens) return null;
    final big = fa.aOnly.where((r) => r.$2 - r.$1 >= 3).length +
        fa.bOnly.where((r) => r.$2 - r.$1 >= 3).length;
    final small = fa.aOnly.length + fa.bOnly.length - big;
    if (big + (small + 2) ~/ 3 > options.maxDiffRuns) return null;
    // A usable binding needs every hole the util uses.
    final uses = index.templateOf(mi).holeUses;
    var complete = true;
    for (var h = 0; h < uses.length; h++) {
      if (uses[h] > 0 && !bind.containsKey(h)) complete = false;
    }
    return _Cand(
      mi,
      w,
      MatchTier.near,
      ratio,
      aln: fa,
      nearBind: complete ? bind : null,
    );
  }

  // ---- finalising -------------------------------------------------------

  LibFinding? _finalize(ProjectUnit pu, _Cand c, List<LibReject> rejects) {
    final m = index.members[c.mi];
    final w = c.win;
    final startOff = w.so;
    final endOff = w.eo;
    final loc = pu.norm.lineInfo;
    final sl = loc.getLocation(startOff);
    final el = loc.getLocation(endOff);

    void reject(String why) {
      stats.rejected[why] = (stats.rejected[why] ?? 0) + 1;
      rejects.add(LibReject(pu.rel, m.id, sl.lineNumber, why));
    }

    final member = w.memberIdx >= 0 ? pu.members[w.memberIdx] : null;
    // The code is (part of) the definition of a util, not a use site that should call one.
    final pkg = projectPackage;
    if (pkg != null &&
        pu.rel.startsWith('lib/') &&
        m.importUri.startsWith('package:$pkg/')) {
      stats.selfSkipped++;
      reject('own-package: this file belongs to $pkg, which defines the util');
      return null;
    }
    if (member != null && member.name == m.name && member.name.isNotEmpty) {
      stats.selfSkipped++;
      reject('own-definition: the enclosing member is the util itself');
      return null;
    }
    if (member != null &&
        member.inExtension &&
        member.name.isNotEmpty &&
        (member.e - member.s) - (w.e - w.s) <= 16) {
      // An extension member that consists of nothing but the util's body is the project's own helper.
      stats.selfSkipped++;
      reject('own-helper: the enclosing extension member only wraps this code');
      return null;
    }
    final windowText = pu.source.substring(startOff, endOff);
    final snippet = windowText.length <= 400
        ? windowText
        : '${windowText.substring(0, 400)}...';
    final hash = sha1
        .convert(utf8.encode('${m.id}|${pu.text.sublist(w.s, w.e).join(' ')}'))
        .toString()
        .substring(0, 16);

    // Holes -> project expressions.
    Map<int, (int, int)> ranges = <int, (int, int)>{};
    if (c.ur != null) {
      ranges = c.ur!.holes;
    } else if (c.nearBind != null) {
      ranges = <int, (int, int)>{
        for (final e in c.nearBind!.entries) e.key: (e.value, e.value + 1),
      };
    }
    final holes = <int, BoundHole>{};
    for (final e in ranges.entries) {
      final a = e.value.$1;
      final b = e.value.$2;
      holes[e.key] = BoundHole(pu.exprText(a, b), pu.text.sublist(a, b));
    }
    final bindings = <String, String>{
      for (final e in holes.entries)
        if (e.key < m.holeNames.length)
          (m.holeNames[e.key] == '__recv' ? 'this' : m.holeNames[e.key]):
              e.value.text,
    };

    // Leaks: variables declared in the replaced code and used elsewhere.
    String? leak;
    if (w.kind == WinKind.run && member != null) {
      final declared = pu.declaredTexts(w.s, w.e);
      if (declared.isNotEmpty) {
        for (var i = w.e; i < member.e && i < pu.text.length; i++) {
          if (declared.contains(pu.text[i])) {
            leak =
                'variable `${pu.text[i]}` declared in the replaced code is used afterwards';
            break;
          }
        }
      }
    }
    if (leak == null && ranges.isNotEmpty) {
      final declared = pu.declaredTexts(w.s, w.e);
      for (final r in ranges.values) {
        for (var i = r.$1; i < r.$2 && leak == null; i++) {
          if (declared.contains(pu.text[i]))
            leak =
                'argument uses `${pu.text[i]}`, declared inside the replaced code';
        }
      }
    }

    String? noFix; // why no call can be offered
    CallPlan? plan;
    if (leak != null) {
      noFix = leak;
    } else if (member != null && member.name == m.name) {
      noFix = 'enclosing function has the util\'s name; the call could recurse';
    } else if (c.tier == MatchTier.near && c.nearBind == null) {
      noFix =
          'operands of the near copy could not be bound to the util parameters';
    } else {
      plan = planCall(
        m,
        holes,
        index.templateOf(c.mi).holeUses,
        conditionalUses(m),
        declTypeOf: member?.declTypes ?? const <String, String>{},
      );
      if (!plan.ok) noFix = plan.reject;
    }

    if (c.tier != MatchTier.near) {
      // Exact / literal-changed copies need a full binding to be useful.
      if (noFix != null) {
        reject(noFix);
        return null;
      }
    }

    String? replacement;
    if (plan != null && plan.ok) {
      replacement = w.kind == WinKind.run ? 'return ${plan.call};' : plan.call;
    }

    var proof = 'not-applicable';
    var safety = 'review';
    var confidence = 0.0;
    var message = '';
    var diverges = false;
    final diffs = <String>[];
    final what = m.container.isEmpty ? m.name : m.qualified;

    switch (c.tier) {
      case MatchTier.exact:
        var ok = false;
        if (options.proveSafe) {
          final pr = proveInline(m, holes, windowText, w.kind);
          ok = pr.ok;
          proof = pr.ok ? 'ok' : pr.reason;
        } else {
          proof = 'skipped';
        }
        if (ok) {
          safety = 'safe';
          confidence = (0.93 + (m.tokens.length / 1000).clamp(0.0, 0.04)).clamp(
            0.0,
            0.99,
          );
          message =
              'This code reimplements saropa_dart_utils `$what`; replace it with `$replacement`'
              '${_asFn(w.kind)}. Verified: inlining the util at this call site reproduces the code exactly.';
        } else if (options.includeUnproven) {
          confidence = 0.78;
          message =
              'This code looks like a copy of saropa_dart_utils `$what` (${proof.isEmpty ? 'unverified' : proof}); '
              'consider `$replacement`.';
        } else {
          reject('unproven: $proof');
          return null;
        }
      case MatchTier.literal:
        final ds = c.ur!.litDiffs;
        for (final d in ds) {
          diffs.add(
            'literal ${_show(d.targetValue)} here vs ${_show(d.templateValue)} in the util',
          );
        }
        confidence = (0.55 + 0.2 * c.similarity).clamp(0.0, 0.8);
        message =
            'Near copy of saropa_dart_utils `$what` except literal(s): ${diffs.join('; ')}. '
            'Check the literal is intended before replacing with `$replacement`.';
        proof = 'literals-differ';
      case MatchTier.near:
        diverges = true;
        final al = c.aln!;
        final tl3 = index.l3Of_(c.mi);
        final miss = <String>[
          for (final r in al.aOnly)
            if (r.$2 - r.$1 >= 3 && _describeRun(m, r) != null)
              _describeRun(m, r)!,
        ];
        final extra = <String>[
          for (final r in al.bOnly)
            if (r.$2 - r.$1 >= 3) pu.norm.textOf(w.s + r.$1, w.s + r.$2),
        ];
        for (final x in miss) {
          diffs.add('your version lacks `$x`');
        }
        for (final x in extra) {
          diffs.add(
            'your version has extra `${x.length > 60 ? '${x.substring(0, 57)}...' : x}`',
          );
        }
        if (diffs.isEmpty) {
          reject('near-miss differs only in operands');
          return null;
        }
        confidence = (0.45 + 0.4 * ((c.similarity - 0.75) / 0.25)).clamp(
          0.4,
          0.85,
        );
        if (replacement == null) confidence *= 0.9;
        message =
            'Near copy of saropa_dart_utils `$what` (${(c.similarity * 100).round()}% similar) that is not '
            'identical: ${diffs.take(3).join('; ')}. Possible missing edge-case handling'
            '${replacement != null ? '; `$replacement` has the util behaviour' : ''}.';
        proof = 'not-identical';
        if (tl3.isEmpty) return null;
    }

    return LibFinding(
      member: m,
      rel: pu.rel,
      tier: c.tier,
      similarity: c.similarity,
      safety: safety,
      confidence: confidence,
      message: message,
      snippet: snippet,
      hash: hash,
      startOffset: startOff,
      endOffset: endOff,
      startLine: sl.lineNumber,
      startCol: sl.columnNumber,
      endLine: el.lineNumber,
      endCol: el.columnNumber,
      replacement: replacement,
      diverges: diverges,
      proof: proof,
      bindings: bindings,
      diffs: diffs,
      windowTokens: w.e - w.s,
      windowKind: w.kind,
    );
  }

  String _asFn(WinKind k) =>
      k == WinKind.run ? ' (replaces the statements)' : '';

  String _show(String v) {
    if (v.startsWith('s:')) return "'${v.substring(2)}'";
    return v;
  }

  /// Readable text of an unmatched template run (`[from, to)`), skipping runs
  /// made only of parameter holes.
  String? _describeRun(UtilMember m, (int, int) r) {
    final names = m.holeNames;
    final parts = <String>[];
    var real = false;
    for (var i = r.$1; i < r.$2 && i < m.tokens.length; i++) {
      final h = m.holeOfToken[i];
      if (h >= 0) {
        parts.add(names[h] == '__recv' ? 'this' : names[h]);
      } else {
        final t = m.tokens[i];
        parts.add(
          m.lits[i] != null
              ? _show(m.lits[i]!)
              : (localTokenRe.hasMatch(t) ? '_' : t),
        );
        real = true;
      }
    }
    if (!real) return null;
    final s = parts
        .join(' ')
        .replaceAll(' (', '(')
        .replaceAll('( ', '(')
        .replaceAll(' )', ')')
        .replaceAll(' .', '.')
        .replaceAll('. ', '.')
        .replaceAll(' ;', ';')
        .replaceAll(' ,', ',');
    return s.length > 80 ? '${s.substring(0, 77)}...' : s;
  }
}
