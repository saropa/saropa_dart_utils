/// Interestingness scoring (plan 06 section 8): entropy, control flow,
/// callee diversity, literal ratio.
library;

import 'dart:math' as math;

import '../block_extractor.dart';
import '../block_normalizer.dart';
import '../clone_models.dart';

const Set<String> _control = <String>{
  'if',
  'for',
  'while',
  'switch',
  'catch',
  'case',
  '&&',
  '||',
  '?',
  'do',
};

/// Interest in 0..1 for tokens `[start, end)`.
double interestOf(List<NormToken> toks, int start, int end) {
  final n = end - start;
  if (n <= 0) return 0;
  final counts = <String, int>{};
  final ids = <String>{};
  final callees = <String>{};
  var cf = 0, lit = 0;
  for (var i = start; i < end; i++) {
    final t = toks[i];
    counts[t.struct] = (counts[t.struct] ?? 0) + 1;
    if (_control.contains(t.exact)) cf++;
    if (t.litKind != null) lit++;
    if (t.exact.startsWith('id:') || t.local != null) {
      ids.add(t.local != null ? 'l:${t.local}' : t.exact);
      if (i + 1 < end && toks[i + 1].exact == '(' && t.local == null) {
        callees.add(t.exact);
      }
    }
  }
  var h = 0.0;
  for (final c in counts.values) {
    final p = c / n;
    h -= p * math.log(p) / math.ln2;
  }
  final normH = (h / 4.5).clamp(0.0, 1.0);
  final dId = (ids.length / n * 3).clamp(0.0, 1.0);
  final base =
      0.35 * normH +
      0.25 * math.min(cf / 6, 1) +
      0.25 * math.min(callees.length / 8, 1) +
      0.15 * dId;
  final litRatio = lit / n;
  return (base * math.pow(1 - litRatio, 1.5)).clamp(0.0, 1.0).toDouble();
}

/// [interestOf] for a block of [unit].
double interestOfBlock(FileUnit unit, CloneBlock b) =>
    interestOf(unit.tokens, b.tokStart, b.tokEnd);
