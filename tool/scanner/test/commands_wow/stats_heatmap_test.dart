@Tags(['slow'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/commands/wow_stats.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late Directory proj;
  setUp(() => proj = copyDemo());
  tearDown(() => proj.deleteSync(recursive: true));

  test('stats: text report, json document and exit codes', () async {
    final Run t = await cli(<String>['stats', proj.path, '--no-record']);
    expect(t.code, 0);
    expect(t.out, contains('Adoption'));
    expect(t.out, contains('still replaceable'));
    expect(t.out, contains('Lowest adoption by package'));

    final Run j = await cli(<String>[
      'stats',
      proj.path,
      '--json',
      '--no-record',
    ]);
    expect(j.code, 0);
    final Map<String, dynamic> d = j.json;
    expect((d['overall'] as Map)['replaceable'], greaterThan(0));
    expect(d['perFile'], isNotEmpty);
    expect(
      ((d['impact'] as Map)['all'] as Map)['minutesSaved'],
      greaterThan(0),
    );
    expect((d['impact'] as Map)['estimate'], isTrue);

    final Run gate = await cli(<String>[
      'stats',
      proj.path,
      '--no-record',
      '--min-adoption',
      '50',
    ]);
    expect(gate.code, 1);
    expect(
      (await cli(<String>['stats', proj.path, '--min-adoption', 'abc'])).code,
      2,
    );
  });

  test('stats: counts adopted util call sites and records a trend', () async {
    final Run first = await cli(<String>['stats', proj.path, '--json']);
    expect(first.json['deltaVsLast'], isNull);
    File(p.join(proj.path, 'lib', 'adopted.dart')).writeAsStringSync('''
import 'package:saropa_dart_utils/string/string_extensions.dart';

String a(String? s) => s.orEmpty();
String b(String? s) => s.orEmpty();
''');
    final Run second = await cli(<String>['stats', proj.path, '--json']);
    expect((second.json['overall'] as Map)['adopted'], greaterThanOrEqualTo(2));
    expect(second.json['deltaVsLast'], isA<num>());
    expect((second.json['trend'] as List).length, 1);
    final Run hist = await cli(<String>['stats', proj.path, '--history']);
    expect(hist.out.trim().split('\n').length, 2);
  });

  test('stats --badge writes shields JSON or SVG', () async {
    final String js = p.join(proj.path, 'badge.json');
    final String svg = p.join(proj.path, 'badge.svg');
    expect(
      (await cli(<String>['stats', proj.path, '--no-record', '--badge', js]))
          .code,
      0,
    );
    expect(
      (await cli(<String>['stats', proj.path, '--no-record', '--badge', svg]))
          .code,
      0,
    );
    final Map<String, dynamic> b =
        jsonDecode(File(js).readAsStringSync()) as Map<String, dynamic>;
    expect(b['schemaVersion'], 1);
    expect(b['label'], 'saropa adoption');
    expect(b['message'], endsWith('%'));
    expect(b['color'], 'red');
    final String s = File(svg).readAsStringSync();
    expect(s, startsWith('<svg'));
    expect(s, contains('saropa adoption'));
  });

  test('badge colours', () {
    expect(badgeColor(null), 'lightgrey');
    expect(badgeColor(85), 'brightgreen');
    expect(badgeColor(45), 'yellow');
    expect(badgeJson(42.4)['message'], '42%');
    expect(badgeSvg(null), contains('n/a'));
  });

  test('heatmap writes a self-contained HTML treemap', () async {
    final String out = p.join(proj.path, 'out', 'heat.html');
    final Run r = await cli(<String>[
      'heatmap',
      proj.path,
      '--output',
      out,
      '--json',
    ]);
    expect(r.code, 0);
    expect(r.json['files'], greaterThan(5));
    expect(r.json['replaceableFindings'], greaterThan(0));
    final String html = File(out).readAsStringSync();
    expect(html, startsWith('<!doctype html>'));
    expect(html, contains('replaceable'));
    expect(html, isNot(contains('<script src=')));
    expect((await cli(<String>['heatmap', p.join(proj.path, 'nope')])).code, 2);
  });
}
