import 'dart:convert';

import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

void main() {
  test('Finding JSON round-trips with the contract shape', () {
    const r = Range(startLine: 10, startCol: 5, endLine: 10, endCol: 42);
    final f = Finding(
      kind: 'replaceable',
      ruleId: 'string.isNullOrEmpty',
      file: 'lib/a.dart',
      range: r,
      severity: 'info',
      message: 'm',
      snippet: 's',
      hash: 'h',
      fix: const Fix(
        safety: 'safe',
        edits: [Edit(file: 'lib/a.dart', range: r, newText: 'x.isNullOrEmpty')],
        addImports: ['package:saropa_dart_utils/string/string_extensions.dart'],
      ),
      related: const [Related(file: 'lib/b.dart', range: r)],
      confidence: 0.9,
    );
    final j = jsonDecode(jsonEncode(f.toJson())) as Map<String, dynamic>;
    expect(
      j.keys,
      containsAll(<String>[
        'kind',
        'ruleId',
        'file',
        'range',
        'severity',
        'message',
        'snippet',
        'hash',
        'fix',
        'related',
        'confidence',
      ]),
    );
    expect(
      (j['range'] as Map).keys,
      containsAll(<String>['startLine', 'startCol', 'endLine', 'endCol']),
    );
    expect(
      ((j['fix'] as Map)['edits'] as List).first,
      containsPair('newText', 'x.isNullOrEmpty'),
    );
    final back = Finding.fromJson(j);
    expect(jsonEncode(back.toJson()), jsonEncode(f.toJson()));
  });

  test('Finding without fix serialises fix as null', () {
    const r = Range(startLine: 1, startCol: 1, endLine: 1, endCol: 2);
    final f = Finding(
      kind: 'duplicate',
      ruleId: 'r',
      file: 'f',
      range: r,
      severity: 'warning',
      message: 'm',
    );
    expect(f.toJson()['fix'], isNull);
    expect(Finding.fromJson(f.toJson()).fix, isNull);
  });

  test('Range.overlaps', () {
    const a = Range(startLine: 1, startCol: 1, endLine: 1, endCol: 10);
    const b = Range(startLine: 1, startCol: 10, endLine: 1, endCol: 12);
    const c = Range(startLine: 1, startCol: 9, endLine: 2, endCol: 1);
    expect(a.overlaps(b), isFalse);
    expect(a.overlaps(c), isTrue);
  });
}
