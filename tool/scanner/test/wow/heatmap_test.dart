import 'package:saropa_scan/src/wow/heatmap.dart';
import 'package:test/test.dart';

void main() {
  test('heatmap html reflects totals, escapes names, colours by ratio', () {
    final String h = renderHeatmapHtml(
      <String, int>{'lib/a.dart': 100, 'lib/<b>.dart': 100, 'test/t.dart': 50},
      <Map<String, dynamic>>[
        <String, dynamic>{
          'kind': 'replaceable',
          'file': 'lib/a.dart',
          'range': <String, int>{'startLine': 1, 'endLine': 50},
        },
        <String, dynamic>{
          'kind': 'replaceable',
          'file': 'lib/a.dart',
          'range': <String, int>{'startLine': 40, 'endLine': 60},
        }, // overlap dedup
        <String, dynamic>{
          'kind': 'duplicate',
          'file': 'test/t.dart',
          'range': <String, int>{'startLine': 1, 'endLine': 5},
        },
      ],
    );
    expect(h, contains('250 LOC, 60 replaceable (24.0%)'));
    expect(h, contains('lib/a.dart'.split('/').last));
    expect(h, isNot(contains('<b>.dart')));
    expect(h, contains('&lt;b&gt;.dart'));
    expect(h, contains('hsl(0,')); // a.dart is 60% replaceable -> fully red
    expect(h, contains('hsl(120,')); // clean file stays green
    expect(
      RegExp('<div').allMatches(h).length,
      RegExp('</div>').allMatches(h).length,
    );
  });

  test('empty input does not crash', () {
    expect(
      renderHeatmapHtml(<String, int>{}, <Map<String, dynamic>>[]),
      contains('0 LOC'),
    );
  });
}
