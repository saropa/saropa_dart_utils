import 'package:saropa_scan/src/wow/sarif_ci.dart';
import 'package:test/test.dart';

Map<String, dynamic> f(
  String file,
  int line, {
  String sev = 'warning',
  String? hash,
  String snip = 'a',
}) =>
    <String, dynamic>{
      'kind': 'replaceable',
      'ruleId': 'string.isNullOrEmpty',
      'file': file,
      'range': <String, int>{
        'startLine': line,
        'startCol': 3,
        'endLine': line,
        'endCol': 9,
      },
      'severity': sev,
      'message': 'Use x, 100%: ok',
      'snippet': snip,
      if (hash != null) 'hash': hash,
    };

void main() {
  test('SARIF structure', () {
    final Map<String, dynamic> s = toSarif(<Map<String, dynamic>>[
      f('lib/a.dart', 4),
    ]);
    expect(s['version'], '2.1.0');
    final Map<String, dynamic> run =
        (s['runs'] as List<dynamic>).first as Map<String, dynamic>;
    final Map<String, dynamic> res =
        (run['results'] as List<dynamic>).first as Map<String, dynamic>;
    expect(res['ruleId'], 'string.isNullOrEmpty');
    expect(res['level'], 'warning');
    final Map<String, dynamic> region =
        ((res['locations'] as List<dynamic>).first as Map)['physicalLocation']
            ['region'] as Map<String, dynamic>;
    expect(region['startLine'], 4);
    expect(region['startColumn'], 3);
    expect(region['endColumn'], 9);
    expect(sarifText(<Map<String, dynamic>>[]), contains('"results": []'));
  });

  test('github annotations escape properly', () {
    final List<String> a = githubAnnotations(<Map<String, dynamic>>[
      f('lib/a,b.dart', 4),
    ]);
    expect(
      a.single,
      startsWith(
        '::warning file=lib/a%2Cb.dart,line=4,endLine=4,title=string.isNullOrEmpty::',
      ),
    );
    expect(a.single, endsWith('Use x, 100%25: ok'));
  });

  test('baseline survives line shifts, flags only new', () {
    final List<Map<String, dynamic>> old = <Map<String, dynamic>>[
      f('a.dart', 10, snip: 'x == null'),
      f('a.dart', 20, snip: 'x == null'),
    ];
    final Map<String, dynamic> base = createBaseline(old);
    // same two moved down, plus one extra identical copy and one different.
    final List<Map<String, dynamic>> now = <Map<String, dynamic>>[
      f('a.dart', 15, snip: 'x == null'),
      f('a.dart', 25, snip: 'x == null'),
      f('a.dart', 40, snip: 'x == null'),
      f('b.dart', 1, snip: 'y'),
    ];
    final GateResult g = gate(now, base);
    expect(g.suppressed, 2);
    expect(g.newFindings.length, 2);
    expect(g.exitCode, 1);
    expect(gate(old, base).exitCode, 0);
    expect(
      gate(<Map<String, dynamic>>[f('b.dart', 1, sev: 'info')], base).exitCode,
      0,
    );
    expect(
      gate(
        <Map<String, dynamic>>[f('b.dart', 1, sev: 'info')],
        base,
        failOn: 'info',
      ).exitCode,
      1,
    );
    expect(gate(now, null).newFindings.length, 4);
  });

  test('workflow yaml mentions baseline and sarif upload', () {
    final String y = githubWorkflowYaml();
    expect(y, contains('upload-sarif'));
    expect(y, contains('--baseline .saropa_scan/baseline.json'));
  });
}
