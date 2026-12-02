/// ULF (Unified Logic Fingerprint) candidate provider for libmatch.
///
/// The library side hashes the body of every matchable util member (whole body,
/// single returned expression, whole statement sequence) at ULF levels L1..L3
/// into `hash -> member`. The project side hashes every node of a file with the
/// same hasher and looks the hashes up. A hit is only a *candidate region*:
/// binding, effect checks, round-trip proof and finding emission stay in
/// `LibMatcher`.
library;

import '../ulf/node_table.dart';
import '../ulf/ulf_corpus.dart';
import 'util_model.dart';
import '../json_access.dart';

/// Bump when the ULF hasher changes in a way that alters hash values.
const int ulfHashVersion = 1;

/// A project region proposed for a util member.
class UlfRegion {
  const UlfRegion(this.member, this.startOffset, this.endOffset, this.level);
  final int member;
  final int startOffset;
  final int endOffset;

  /// 1..3 (L1 alpha-equal, L2 +literals abstracted, L3 shape only).
  final int level;
}

class _Ref {
  const _Ref(this.member, this.hi, this.kind);
  final int member;
  final int hi;

  /// 0 body, 1 returned expression, 2 statement sequence.
  final int kind;
}

const Set<String> _noiseKinds = <String>{
  'StringInterpolation',
  'AdjacentStrings',
  'SimpleStringLiteral',
  'ListLiteral',
  'SetOrMapLiteral',
  'RecordLiteral',
};

class UlfLibHashes {
  UlfLibHashes._(this._byLevel, this.refCount);

  /// Index = level (0 unused); key = low 64 bits of the hash.
  final List<Map<int, List<_Ref>>> _byLevel;
  final int refCount;

  /// Hashes every matchable member of [members] (each in its own synthetic
  /// top-level function so one parse problem cannot affect another member).
  static UlfLibHashes build(List<UtilMember> members, {int minTokens = 6}) {
    final corpus = UlfCorpus();
    final lv = <Map<int, List<_Ref>>>[
      for (var l = 0; l < kLevels; l++) <int, List<_Ref>>{},
    ];
    var count = 0;
    for (var i = 0; i < members.length; i++) {
      final m = members[i];
      if (!m.matchable || m.body.trim().isEmpty) continue;
      final names = m.bodyNames;
      final src = StringBuffer('dynamic __m$i(')
        ..write(names.map((n) => 'dynamic $n').join(', '))
        ..write(')');
      if (m.isAsync) src.write(' async');
      if (m.bodyIsExpr) {
        src.write(' => ${m.body};');
      } else {
        src.write(' ${m.body}');
      }
      final before = corpus.hasher.members.length;
      corpus.addFile('m$i', src.toString(), lib: true);
      if (corpus.hasher.members.length <= before) continue;
      final um = corpus.hasher.members.last;
      final t = corpus.table;
      final allowed = <String>{...names, 'this'};
      final refs = <int, int>{um.bodyNode: 0, um.retNode: 1, um.seqNode: 2}
        ..remove(-1);
      for (final e in refs.entries) {
        final n = e.key;
        if (t.tokens[n] < minTokens) continue;
        if (_noiseKinds.contains(corpus.hasher.kindName(t.kind[n]))) continue;
        if (!_stateless(corpus, n, allowed)) continue;
        for (var l = 1; l < kLevels; l++) {
          (lv[l][t.lo(n, l)] ??= <_Ref>[]).add(_Ref(i, t.hi(n, l), e.value));
          count++;
        }
      }
    }
    return UlfLibHashes._(lv, count);
  }

  static bool _stateless(UlfCorpus c, int node, Set<String> allowed) {
    final t = c.table;
    final off = t.fvOff[node];
    if (off < 0) return true;
    final cnt = t.fvCnt[node];
    for (var i = 0; i < cnt; i++) {
      if (!allowed.contains(c.hasher.nameOf(t.fvPool[off + 2 * i])))
        return false;
    }
    return true;
  }

  // ---- artefact (libindex.json "ulf" key) -------------------------------

  Map<String, dynamic> toJson() {
    final refs = <List<Object>>[];
    for (var l = 1; l < kLevels; l++) {
      _byLevel[l].forEach((lo, list) {
        for (final r in list) {
          refs.add(<Object>[
            r.member,
            l,
            lo.toRadixString(16),
            r.hi.toRadixString(16),
            r.kind,
          ]);
        }
      });
    }
    return <String, dynamic>{'v': ulfHashVersion, 'refs': refs};
  }

  /// Null when [j] is absent, from another hasher version, or malformed.
  static UlfLibHashes? fromJson(Map<String, dynamic>? j, int memberCount) {
    if (j == null || j['v'] != ulfHashVersion) return null;
    try {
      final lv = <Map<int, List<_Ref>>>[
        for (var l = 0; l < kLevels; l++) <int, List<_Ref>>{},
      ];
      var count = 0;
      // WHY: typed reader (json_access) instead of a raw literal-key cast; wrong/missing key -> FormatException, not TypeError.
      for (final e in (jsonReq<List<dynamic>>(j, 'refs'))) {
        final r = e as List<dynamic>;
        final mi = r[0] as int;
        if (mi < 0 || mi >= memberCount) return null;
        final l = r[1] as int;
        if (l < 1 || l >= kLevels) return null;
        // tryParse: a corrupt hash makes the whole cache invalid (null), the
        // same outcome the surrounding catch produced from the old throw.
        final lo = int.tryParse(r[2] as String, radix: 16);
        final hi = int.tryParse(r[3] as String, radix: 16);
        if (lo == null || hi == null) return null;
        (lv[l][lo] ??= <_Ref>[]).add(_Ref(mi, hi, r[4] as int));
        count++;
      }
      return UlfLibHashes._(lv, count);
    } on Object {
      return null;
    }
  }

  /// One reusable corpus for project files (hashes are content based, so sharing the
  /// identifier table across files is safe).
  UlfCorpus? _scratch;

  // ---- project side -------------------------------------------------------

  /// Candidate regions of one project file, levels 1..[maxLevel]. One region
  /// per (member, range); the lowest level wins.
  List<UlfRegion> regionsFor(
    String rel,
    String source, {
    int maxLevel = 2,
    int minTokens = 6,
  }) {
    final corpus = _scratch ??= UlfCorpus()..clear();
    corpus.clear();
    corpus.addFile(rel, source);
    final t = corpus.table;
    final seen = <String, int>{};
    final out = <UlfRegion>[];
    for (var n = 0; n < t.length; n++) {
      if (t.tokens[n] < minTokens) continue;
      for (var l = 1; l <= maxLevel && l < kLevels; l++) {
        final list = _byLevel[l][t.lo(n, l)];
        if (list == null) continue;
        final hi = t.hi(n, l);
        for (final r in list) {
          if (r.hi != hi) continue;
          final key = '${r.member}:${t.start[n]}:${t.end[n]}';
          if (seen.containsKey(key)) continue;
          seen[key] = l;
          out.add(UlfRegion(r.member, t.start[n], t.end[n], l));
        }
      }
    }
    return out;
  }
}
