import 'package:saropa_scan/src/catalog/catalog.dart';
import 'package:saropa_scan/src/explain/explain.dart';
import 'package:saropa_scan/src/match/token_matcher.dart';
import 'package:saropa_scan/src/normalize/normalize.dart';
import 'package:test/test.dart';

const _rule = CatalogEntry(
  id: 'string.capitalize',
  util: 'capitalize',
  import: 'package:saropa_dart_utils/x.dart',
  pattern: r'$1[0].toUpperCase() + $1.substring(1)',
  replacement: r'$1.capitalize()',
  confidence: 0.9,
  safety: 'safe',
  matcher: 'tokens',
);

void main() {
  test('explain reports tokens, holes, confidence, safety', () {
    final x = explainAt(
      'String c(String s) => s[0].toUpperCase() + s.substring(1);\n',
      'lib/t.dart',
      1,
      [_rule],
    );
    expect(x.flagged, isTrue);
    final r = x.rules.single;
    expect(r.holes['1'], 's');
    final text = x.render();
    expect(text, contains('tier safe'));
    expect(text, contains('0.9'));
  });

  test('explain shows suppression as dropped', () {
    final x = explainAt(
      '// saropa_scan:ignore string.capitalize\nString c(String s) => s[0].toUpperCase() + s.substring(1);\n',
      'lib/t.dart',
      2,
      [_rule],
    );
    expect(x.flagged, isFalse);
    expect(x.render(), contains('suppressed'));
  });

  test('why-not finds first failing token', () {
    final u = normalizeSource(
      'String c(String s) => s[0].toUpperCase() + s.substring(2);\n',
      options: const NormalizeOptions(renameLocals: false),
    );
    final n = nearestMiss(
      u,
      _rule,
      CompiledPattern.compile(_rule.pattern)!,
      1,
    )!;
    expect(n.reason, isNot('matches'));
    expect(n.score, greaterThan(0.5));
    expect(n.expected, '1');
    expect(n.actual, '2');
  });

  test('why-not reports matches when rule fires', () {
    final u = normalizeSource(
      'String c(String s) => s[0].toUpperCase() + s.substring(1);\n',
      options: const NormalizeOptions(renameLocals: false),
    );
    expect(
      nearestMiss(u, _rule, CompiledPattern.compile(_rule.pattern)!, 1)!.reason,
      'matches',
    );
    expect(closestRules(u, [_rule], 1).single.ruleId, 'string.capitalize');
  });

  test('cluster alignment classifies causes and infers holes', () {
    NormalizedUnit n(String s) => normalizeSource(s);
    final a = n('f(x){ return x * 100 + 1; }').tokens;
    final b = n('f(x){ return x * 200 - 1; }').tokens;
    final al = alignTokens(a, b);
    expect(al.byCause[DiffCause.operator], 1);
    expect(al.inferredHoles.keys.single, contains('->'));
    expect(al.similarity, lessThan(1));
    expect(al.explainSimilarity(), contains('%'));
  });

  test('provenance: last layer wins and is named', () {
    final m = mergeWithProvenance([
      ('default', {'k': 1}),
      ('cli', {'k': 2}),
    ]);
    expect(m['k']!.source, 'cli');
    expect(
      excludingGlob(
          'a/b.g.dart',
          [
            'x/**',
            '**.g.dart',
          ],
          (g, p) => p.endsWith('.g.dart') && g.contains('g.dart')),
      '**.g.dart',
    );
  });
}
