import 'dart:io';

import 'package:saropa_scan/src/wow/adoption_score.dart';
import 'package:test/test.dart';

Map<String, dynamic> f(String file) => <String, dynamic>{
      'kind': 'replaceable',
      'file': file,
    };

void main() {
  test('countUtilUsages needs import and ignores comments', () {
    const String src =
        "import 'package:saropa_dart_utils/string/string_extensions.dart';\n"
        '// a.isNullOrEmpty\n'
        'void m(String? a){ if (a.isNullOrEmpty) {} a.capitalize(); }\n';
    expect(countUtilUsages(src, <String>{'isNullOrEmpty', 'capitalize'}), 2);
    expect(
      countUtilUsages('void m(){ x.capitalize(); }', <String>{'capitalize'}),
      0,
    );
  });

  test('computeAdoption per file / package / overall', () {
    final AdoptionReport r = computeAdoption(
      <Map<String, dynamic>>[
        f('lib/a/x.dart'),
        f('lib/a/x.dart'),
        f('lib/b/y.dart'),
        f('bin/z.dart'),
      ],
      <String, int>{'lib/a/x.dart': 2, 'lib/c/w.dart': 5},
    );
    expect(r.perFile['lib/a/x.dart']!.percent, 50);
    expect(r.perPackage['lib/a']!.replaceable, 2);
    expect(r.perPackage['lib/c']!.percent, 100);
    expect(r.perFile['lib/b/y.dart']!.percent, 0);
    expect(r.overall.adopted, 7);
    expect(r.overall.replaceable, 4);
    expect(
      computeAdoption(
        <Map<String, dynamic>>[],
        <String, int>{},
      ).overall.percent,
      isNull,
    );
  });

  test('history trend with deltas, corrupt files skipped', () {
    final Directory d = Directory.systemTemp.createTempSync('adopt');
    addTearDown(() => d.deleteSync(recursive: true));
    appendAdoptionHistory(
      d.path,
      computeAdoption(
        <Map<String, dynamic>>[f('a.dart'), f('a.dart')],
        <String, int>{'a.dart': 2},
      ),
      now: DateTime.utc(2026, 1, 1),
    );
    appendAdoptionHistory(
      d.path,
      computeAdoption(
        <Map<String, dynamic>>[f('a.dart')],
        <String, int>{'a.dart': 3},
      ),
      now: DateTime.utc(2026, 1, 2),
    );
    File('${d.path}/.saropa_scan/history/adoption_zzz.json')
        .writeAsStringSync('{bad');
    final List<TrendPoint> t = loadAdoptionTrend(d.path);
    expect(t.length, 2);
    expect(t[0].percent, 50);
    expect(t[1].percent, 75);
    expect(t[1].delta, 25);
    expect(
      renderAdoptionLine(
        computeAdoption(
          <Map<String, dynamic>>[f('a.dart')],
          <String, int>{'a.dart': 3},
        ),
        t,
      ),
      contains('+25.0 vs last'),
    );
  });
}
