import 'package:saropa_scan/src/wow/impact.dart';
import 'package:saropa_scan/src/wow/pr_description.dart';
import 'package:test/test.dart';

Map<String, dynamic> fnd(
  String rule,
  String snip,
  int lines,
  String newText, {
  String safety = 'safe',
  String file = 'a.dart',
}) =>
    <String, dynamic>{
      'kind': 'replaceable',
      'ruleId': rule,
      'file': file,
      'snippet': snip,
      'range': <String, int>{'startLine': 1, 'endLine': lines},
      'fix': <String, dynamic>{
        'safety': safety,
        'edits': <dynamic>[
          <String, dynamic>{'newText': newText},
        ],
        'addImports': <String>['package:saropa_dart_utils/x.dart'],
      },
    };

void main() {
  test('branchCount ignores nullable types', () {
    expect(branchCount('String? a = b == null || b.isEmpty ? x : y;'), 2);
    expect(branchCount('if (a && b) {}'), 2);
  });

  test('impact of a 4-line snippet replaced by 1 line', () {
    final Impact i = impactOf(
      fnd(
        'r',
        'if (a == null || a.isEmpty) { return b; }',
        4,
        'a.isNullOrEmpty',
      ),
    );
    expect(i.locSaved, 3);
    expect(i.complexityRemoved, 2);
    expect(i.minutesSaved, closeTo(3 * 0.25 + 2 * 1.5, 1e-9));
  });

  test('never negative, floor 0.5 min, duplicates ignored in per-finding', () {
    expect(impactOf(fnd('r', 'x', 1, 'y')).locSaved, 0);
    expect(impactOf(fnd('r', 'x', 1, 'y')).minutesSaved, 0.5);
    expect(impactOf(<String, dynamic>{'kind': 'duplicate'}).minutesSaved, 0);
  });

  test('cluster, totals, safeOnly, byRule', () {
    expect(clusterImpact(3, 10).locSaved, 17);
    final List<Map<String, dynamic>> fs = <Map<String, dynamic>>[
      fnd('a', 'if (x) {}', 3, 'y'),
      fnd('b', 'x', 2, 'y', safety: 'review'),
    ];
    expect(totalImpact(fs).locSaved, 3);
    expect(totalImpact(fs, safeOnly: true).locSaved, 2);
    expect(impactByRule(fs).first.key, 'a');
  });

  test('PR description and changelog', () {
    final List<Map<String, dynamic>> fs = <Map<String, dynamic>>[
      fnd('string.isNullOrEmpty', 'a == null', 3, 'a.isNullOrEmpty'),
      fnd(
        'string.isNullOrEmpty',
        'b == null',
        3,
        'b.isNullOrEmpty',
        file: 'b.dart',
      ),
    ];
    final String pr = buildPrDescription(
      fs,
      libVersion: '1.6.3',
      attribution: 'ATTR',
    );
    expect(pr, contains('2 hand-rolled snippet(s) in 2 file(s)'));
    expect(pr, contains('| `string.isNullOrEmpty` | 2 | 2 |'));
    expect(pr, contains('package:saropa_dart_utils/x.dart'));
    expect(pr.trimRight(), endsWith('ATTR'));
    final String cl = buildChangelogEntry(
      fs,
      version: '1.2.0',
      date: '2026-01-01',
    );
    expect(cl, contains('## [1.2.0] - 2026-01-01'));
    expect(cl, contains('Replaced 2 hand-rolled `string.isNullOrEmpty`'));
  });
}
