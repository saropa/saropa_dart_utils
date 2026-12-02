/// Matching project functions against library members across inlining levels.
library;

import 'expand.dart';
import 'hashing.dart';
import 'index.dart';
import 'model.dart';

/// Which side needed inlining for the match.
enum InlineCase {
  /// Library composite equals the flat project function (case 1).
  libraryInlined,

  /// Project's own helpers inlined equal the library member (case 2).
  projectInlined,

  /// Both sides needed expansion.
  both,

  /// Equal without any inlining (plain clone, not reported by default).
  direct,
}

/// One match with its evidence.
class InlineMatch {
  InlineMatch(
    this.project,
    this.lib,
    this.projectLevel,
    this.libLevel,
    this.kind,
    this.evidence,
    this.caveats,
  );
  final FnDef project;
  final FnDef lib;
  final LevelHash projectLevel;
  final LevelHash libLevel;
  final InlineCase kind;
  final String evidence;
  final List<String> caveats;

  Map<String, Object?> toJson() => <String, Object?>{
        'project': project.id,
        'lib': lib.id,
        'kind': kind.name,
        'projectLevel': projectLevel.level,
        'libLevel': libLevel.level,
        'evidence': evidence,
        if (caveats.isNotEmpty) 'caveats': caveats,
      };
}

String _short(String id) => id.split('#').last;

/// Hash-join of project levels against library levels.
class InlineMatcher {
  InlineMatcher(
    this.project,
    this.lib, {
    int maxDepth = 2,
    int budgetTokens = 800,
    this.minTokens = 12,
    this.hasher = const NormalizerHasher(),
  })  : pEx = Expander(project, maxDepth: maxDepth, budgetTokens: budgetTokens),
        lEx = Expander(lib, maxDepth: maxDepth, budgetTokens: budgetTokens);
  final FnIndex project;
  final FnIndex lib;
  final Expander pEx;
  final Expander lEx;
  final int minTokens;
  final InlineHasher hasher;

  Map<String, List<(FnDef, LevelHash)>>? _libMap;

  Map<String, List<(FnDef, LevelHash)>> get libMap => _libMap ??= () {
        final m = <String, List<(FnDef, LevelHash)>>{};
        for (final f in lib.fns) {
          for (final h in levelHashes(lEx, f, hasher: hasher)) {
            if (h.tokens < minTokens) continue;
            m.putIfAbsent(h.exact, () => <(FnDef, LevelHash)>[]).add((f, h));
          }
        }
        return m;
      }();

  /// All matches (use [includeDirect] to keep level 0 vs level 0).
  List<InlineMatch> matchAll({bool includeDirect = false}) {
    final out = <InlineMatch>[];
    for (final p in project.fns) {
      InlineMatch? best;
      for (final ph in levelHashes(pEx, p, hasher: hasher)) {
        if (ph.tokens < minTokens) continue;
        for (final (lf, lh)
            in libMap[ph.exact] ?? const <(FnDef, LevelHash)>[]) {
          if (lf.id == p.id) continue;
          // Pure delegation (a == b because a only calls b) carries no information.
          if (ph.inlined.contains(lf.id) || lh.inlined.contains(p.id)) continue;
          final kind = ph.level == 0 && lh.level == 0
              ? InlineCase.direct
              : ph.level == 0
                  ? InlineCase.libraryInlined
                  : lh.level == 0
                      ? InlineCase.projectInlined
                      : InlineCase.both;
          if (kind == InlineCase.direct && !includeDirect) continue;
          final ev = StringBuffer('matches ${_short(lf.id)} after inlining ');
          final parts = <String>[
            if (lh.inlined.isNotEmpty)
              'library helper(s) ${lh.inlined.map(_short).toSet().join(', ')}',
            if (ph.inlined.isNotEmpty)
              'project helper(s) ${ph.inlined.map(_short).toSet().join(', ')}',
          ];
          ev.write(parts.isEmpty ? 'nothing (direct)' : parts.join(' and '));
          final m = InlineMatch(p, lf, ph, lh, kind, ev.toString(), <String>[
            ...ph.caveats,
            ...lh.caveats,
          ]);
          if (best == null ||
              (ph.level + lh.level) <
                  (best.projectLevel.level + best.libLevel.level)) best = m;
        }
      }
      if (best != null) out.add(best);
    }
    return out;
  }
}
