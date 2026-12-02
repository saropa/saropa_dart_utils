@Tags(['slow', 'exec'])
library;

import 'package:saropa_scan/src/wow/equivalence.dart';
import 'package:test/test.dart';

void main() {
  test('harness generation contains both sides and samples', () {
    final String h = generateHarness(
      EquivalenceCase(
        id: 't',
        original: 'x == null || x.isEmpty',
        replacement: 'x?.isEmpty ?? true',
      ),
    );
    expect(h, contains('_orig(String? x) => x == null || x.isEmpty'));
    expect(h, contains('null'));
  });

  test('proves equivalent replacement (really runs dart)', () async {
    final EquivalenceResult r = await runEquivalence(
      EquivalenceCase(
        id: 'a',
        original: 'x == null || x.isEmpty',
        replacement: 'x?.isEmpty ?? true',
      ),
      allowExec: true,
    );
    expect(r.ran, isTrue, reason: r.error);
    expect(r.equivalent, isTrue);
    expect(r.samples, greaterThan(5));
  });

  test(
    'detects whitespace-only divergence (isEmpty vs trim().isEmpty)',
    () async {
      final EquivalenceResult r = await runEquivalence(
        EquivalenceCase(
          id: 'b',
          original: 'x == null || x.isEmpty',
          replacement: 'x == null || x.trim().isEmpty',
        ),
        allowExec: true,
      );
      expect(r.ran, isTrue, reason: r.error);
      expect(r.equivalent, isFalse);
      expect(
        r.mismatches.map((Map<String, dynamic> m) => m['input']),
        containsAll(<String>[' ', '\n']),
      );
    },
  );

  test('detects divergent exceptions', () async {
    final EquivalenceResult r = await runEquivalence(
      EquivalenceCase(
        id: 'c',
        type: 'int?',
        original: 'x! + 1',
        replacement: '(x ?? 0) + 1',
      ),
      allowExec: true,
    );
    expect(r.equivalent, isFalse);
    expect(r.mismatches.first['original'], startsWith('THROWS'));
  });

  test('uncompilable replacement is unproven, not equivalent', () async {
    final EquivalenceResult r = await runEquivalence(
      EquivalenceCase(id: 'd', original: 'x', replacement: 'x.noSuchThing()'),
      allowExec: true,
    );
    expect(r.equivalent, isFalse);
    expect(r.ran, isFalse);
  });

  test('applyVerdict upgrades/downgrades safety but never un-unsafes', () {
    Map<String, dynamic> fnd(String s) => <String, dynamic>{
          'fix': <String, dynamic>{'safety': s},
        };
    final EquivalenceResult ok = EquivalenceResult(
      'i',
      true,
      5,
      <Map<String, dynamic>>[],
    );
    final EquivalenceResult bad = EquivalenceResult(
      'i',
      true,
      5,
      <Map<String, dynamic>>[
        <String, dynamic>{'input': ' '},
      ],
    );
    expect(((applyVerdict(fnd('review'), ok))['fix'] as Map)['safety'], 'safe');
    expect(
      ((applyVerdict(fnd('unsafe'), ok))['fix'] as Map)['safety'],
      'unsafe',
    );
    expect(
      ((applyVerdict(fnd('safe'), bad))['fix'] as Map)['safety'],
      'review',
    );
    expect(applyVerdict(fnd('safe'), bad)['equivalence']['proven'], false);
  });
}
