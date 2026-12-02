/// Explainable pairs: "87% (~4 edits)" plus aligned diff ops (plan 03 sec 6).
library;

import '../block_extractor.dart';
import '../block_normalizer.dart';
import '../clone_models.dart';
import 'abstraction.dart';
import 'lcs.dart';
import 'options.dart';

/// One aligned step. [kind] is `=`, `-` (only in A), `+` (only in B) or `~`
/// (replaced); [a]/[b] are the original token texts.
class DiffOp {
  const DiffOp(this.kind, this.a, this.b, [this.cause = '']);
  final String kind;
  final String a;
  final String b;

  /// For `~`: identifier | literal | syntax.
  final String cause;
}

class PairExplanation {
  PairExplanation({
    required this.similarity,
    required this.edits,
    required this.tokensA,
    required this.tokensB,
    required this.aligned,
    required this.renamed,
    required this.literalsDiffer,
    required this.otherReplaced,
    required this.insertedRuns,
    required this.bySetting,
    required this.ops,
  });

  final double similarity;
  final int edits;
  final int tokensA;
  final int tokensB;
  final int aligned;
  final int renamed;
  final int literalsDiffer;
  final int otherReplaced;

  /// Lengths of contiguous inserted/deleted runs.
  final List<int> insertedRuns;

  /// Similarity under alternative abstraction settings (what each knob would
  /// do for this pair), e.g. `literals ignored`.
  final Map<String, double> bySetting;
  final List<DiffOp> ops;

  /// `87% (~4 edits)`.
  String get label => '${(similarity * 100).floor()}% (~$edits edits)';

  String summary() {
    final sb = StringBuffer(
      'S=${similarity.toStringAsFixed(2)}: $aligned/${tokensA > tokensB ? tokensA : tokensB} tokens aligned',
    );
    if (renamed > 0) sb.write(', $renamed renamed');
    if (literalsDiffer > 0) sb.write(', $literalsDiffer literals differ');
    if (otherReplaced > 0) sb.write(', $otherReplaced other tokens replaced');
    if (insertedRuns.isNotEmpty) {
      sb.write(
        ', ${insertedRuns.length} inserted run'
        '${insertedRuns.length == 1 ? '' : 's'} '
        '(${insertedRuns.join('+')} tokens)',
      );
    }
    return sb.toString();
  }

  String toText({int maxOps = 400}) {
    final sb = StringBuffer('$label  ${summary()}\n');
    bySetting.forEach((k, v) {
      sb.writeln('  with $k: ${(v * 100).floor()}%');
    });
    var shown = 0;
    for (final o in ops) {
      if (shown++ >= maxOps) {
        sb.writeln('  ...');
        break;
      }
      switch (o.kind) {
        case '=':
          sb.writeln('    ${o.a}');
        case '-':
          sb.writeln('  - ${o.a}');
        case '+':
          sb.writeln('  + ${o.b}');
        default:
          sb.writeln('  ~ ${o.a}  ->  ${o.b}   [${o.cause}]');
      }
    }
    return sb.toString();
  }
}

String _text(FileUnit u, NormToken t) => u.source.substring(t.offset, t.end);

PairExplanation explainBlocks(
  FileUnit ua,
  CloneBlock a,
  FileUnit ub,
  CloneBlock b,
  CloneOptions o,
) {
  final abs = Abstraction(
    level: o.effectiveLevel,
    ignoreLiterals: o.ignoreLiterals,
    ignoreIdentifiers: o.ignoreIdentifiers,
  );
  final ta = ua.tokens.sublist(a.tokStart, a.tokEnd);
  final tb = ub.tokens.sublist(b.tokStart, b.tokEnd);
  final ca = abs.slice(ua.tokens, a.tokStart, a.tokEnd);
  final cb = abs.slice(ub.tokens, b.tokStart, b.tokEnd);
  final al = align(ca, 0, ca.length, cb, 0, cb.length, floor: 0.3);
  final ops = <DiffOp>[];
  final runs = <int>[];
  var i = 0, j = 0, aligned = 0, renamed = 0, lit = 0, other = 0;
  final script = al.ops ?? const <int>[];
  var x = 0;
  while (x < script.length) {
    if (script[x] == 0) {
      ops.add(DiffOp('=', _text(ua, ta[i]), _text(ub, tb[j])));
      aligned++;
      i++;
      j++;
      x++;
      continue;
    }
    var da = 0, db = 0;
    while (x < script.length && script[x] != 0) {
      if (script[x] == 1) {
        da++;
      } else {
        db++;
      }
      x++;
    }
    final pairs = da < db ? da : db;
    for (var p = 0; p < pairs; p++) {
      final na = ta[i + p], nb = tb[j + p];
      final ka = tokenClass(na), kb = tokenClass(nb);
      final cause = (ka == 'literal' && kb == 'literal')
          ? 'literal'
          : (ka == 'identifier' || kb == 'identifier')
              ? 'identifier'
              : 'syntax';
      if (cause == 'literal') {
        lit++;
      } else if (cause == 'identifier') {
        renamed++;
      } else {
        other++;
      }
      ops.add(DiffOp('~', _text(ua, na), _text(ub, nb), cause));
    }
    for (var p = pairs; p < da; p++) {
      ops.add(DiffOp('-', _text(ua, ta[i + p]), ''));
    }
    for (var p = pairs; p < db; p++) {
      ops.add(DiffOp('+', '', _text(ub, tb[j + p])));
    }
    if (da != db) runs.add((da - db).abs());
    i += da;
    j += db;
  }
  double at(Abstraction other) {
    final xa = other.slice(ua.tokens, a.tokStart, a.tokEnd);
    final xb = other.slice(ub.tokens, b.tokStart, b.tokEnd);
    return align(xa, 0, xa.length, xb, 0, xb.length, floor: 0.3).ratio;
  }

  final by = <String, double>{};
  if (!o.ignoreLiterals) {
    by['literals ignored'] = at(
      Abstraction(
        level: o.effectiveLevel,
        ignoreLiterals: true,
        ignoreIdentifiers: o.ignoreIdentifiers,
      ),
    );
  }
  if (!o.ignoreIdentifiers) {
    by['identifier names ignored'] = at(
      Abstraction(
        level: 3,
        ignoreLiterals: o.ignoreLiterals,
        ignoreIdentifiers: true,
      ),
    );
  }
  return PairExplanation(
    similarity: al.ratio,
    edits: al.edits,
    tokensA: ca.length,
    tokensB: cb.length,
    aligned: aligned,
    renamed: renamed,
    literalsDiffer: lit,
    otherReplaced: other,
    insertedRuns: runs,
    bySetting: by,
    ops: ops,
  );
}
