import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/libmatch/libmatch.dart';
import 'package:test/test.dart';

String _fn(String name) {
  const shapes = <String>[
    'total += xs.fold<int>(0, (a, b) => a + b);',
    'if (xs.isEmpty) { total -= 1; }',
    'for (final x in xs) { total ^= x; }',
    'total = total > 100 ? total - 100 : total + 3;',
    'xs.sort((a, b) => b.compareTo(a));',
    "print('count: \${xs.length}');",
    'total += xs.length.abs();',
    'while (total > 1000) { total ~/= 2; }',
    'xs.removeWhere((x) => x.isNegative);',
    'final top = xs.isEmpty ? 0 : xs.reduce((a, b) => a > b ? a : b);',
  ];
  return 'int $name(List<int> xs) {\n  var total = 0;\n${shapes.map((s) => '  $s').join('\n')}\n  return total;\n}\n';
}

Future<(int, String, String)> cli(List<String> args) async {
  final o = StringBuffer(), e = StringBuffer();
  final code = await runCli(args, out: o, err: e);
  return (code, o.toString(), e.toString());
}

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('dog2');
    File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
    Directory(p.join(dir.path, 'lib')).createSync();
    Directory(p.join(dir.path, 'test')).createSync();
    for (final n in <String>['a_test.dart', 'b_test.dart']) {
      File(p.join(dir.path, 'test', n)).writeAsStringSync(_fn('f${n[0]}'));
    }
    File(p.join(dir.path, 'lib', 'x.dart'))
        .writeAsStringSync('int unique(int a) => a + 41;\n');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  group('dupes low-priority paths', () {
    test(
        'duplicate only in test/: hidden by default, found with --low-priority normal and --include-tests',
        () async {
      final base = <String>[
        'dupes',
        dir.path,
        '--no-log',
        '--format',
        'json',
        '--min-statements',
        '6',
      ];
      final def = jsonDecode((await cli(base)).$2) as Map<String, dynamic>;
      expect((def['findings'] as List), isEmpty);
      for (final extra in <List<String>>[
        <String>['--low-priority', 'normal'],
        <String>['--include-tests'],
      ]) {
        final r = jsonDecode(
          (await cli(<String>[...base, ...extra])).$2,
        ) as Map<String, dynamic>;
        expect((r['findings'] as List), isNotEmpty, reason: extra.join(' '));
      }
    });

    test(
        '--no-noise-filter / --include-generated / --why-filtered are accepted; why-filtered adds meta.noise',
        () async {
      final r = await cli(<String>[
        'dupes',
        dir.path,
        '--no-log',
        '--format',
        'json',
        '--why-filtered',
        '--no-noise-filter',
        '--include-generated',
      ]);
      final j = jsonDecode(r.$2) as Map<String, dynamic>;
      expect(j['noise'], isA<Map<String, dynamic>>());
      expect(j['summary']['resolve'], isA<Map>());
      final t = await cli(<String>[
        'dupes',
        dir.path,
        '--no-log',
        '--why-filtered',
      ]);
      expect(t.$3, contains('noise filters:'));
    });
  });

  group('JSON summary shape', () {
    test('scan json carries summary.resolve and summary.libmatch', () async {
      File(p.join(dir.path, 'lib', 'y.dart'))
          .writeAsStringSync('bool f(List<int> a) => a.isEmpty;\n');
      final r = await cli(<String>[
        'scan',
        dir.path,
        '--no-log',
        '--all',
        '--format',
        'json',
      ]);
      final s = (jsonDecode(r.$2) as Map<String, dynamic>)['summary']
          as Map<String, dynamic>;
      expect((s['resolve'] as Map).keys.toSet(), <String>{
        'confirmed',
        'dropped',
        'unresolved',
        'hiddenTypeAmbiguous',
      });
      // --all hides nothing, so this is 0 by definition.
      expect(s['resolve']['hiddenTypeAmbiguous'], 0);
      expect((s['libmatch'] as Map).keys.toSet(), <String>{
        'exact',
        'near',
        'dropped',
      });
      expect(s['libmatch'].values.every((v) => v is int), isTrue);
    });

    test('dupes json has the same keys', () async {
      final r = await cli(<String>[
        'dupes',
        dir.path,
        '--no-log',
        '--format',
        'json',
      ]);
      final s = (jsonDecode(r.$2) as Map<String, dynamic>)['summary']
          as Map<String, dynamic>;
      expect(s['resolve'], <String, int>{
        'confirmed': 0,
        'dropped': 0,
        'unresolved': 0,
        'hiddenTypeAmbiguous': 0,
      });
      expect(s['libmatch'], <String, int>{'exact': 0, 'near': 0, 'dropped': 0});
    });

    test('renderResolveLine mirrors the JSON counts', () {
      expect(
        renderResolveLine(
          resolveSummary(confirmed: 3, dropped: 2, unresolved: 1),
        ),
        allOf(
          contains('3 confirmed'),
          contains('2 dropped'),
          contains('1 unresolved'),
        ),
      );
      expect(renderResolveLine(resolveSummary(confirmed: 3)), isNull);
    });
  });

  group('stderr hygiene', () {
    test(
        'default scan writes no debug output (DBG) to stderr; every line is the footer or a note',
        () async {
      final r = await cli(<String>['scan', dir.path, '--no-log']);
      expect(r.$3, isNot(contains('DBG')));
      for (final l in r.$3.split('\n').where((l) => l.trim().isNotEmpty)) {
        expect(
          l.trimLeft().startsWith('{'),
          isFalse,
          reason: 'no JSONL on stderr: $l',
        );
      }
    });
  });

  group('libmatch options', () {
    test(
        'near gate: default hides near copies below 0.95, loose and --include-unproven show them',
        () {
      const d = LibMatchOptions();
      expect(d.showsNear(0.9), isFalse);
      expect(d.showsNear(0.95), isTrue);
      expect(
        LibMatchOptions.preset(LibMatchPreset.loose).showsNear(0.76),
        isTrue,
      );
      expect(d.copyWith(includeUnproven: true).showsNear(0.8), isTrue);
    });
  });
}
