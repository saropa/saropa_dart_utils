import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/clones/clones.dart';
import 'package:saropa_scan/src/dupes_command.dart'
    show CoreDupesCommand, buildCloneOptions;
import 'package:args/args.dart';
import 'package:test/test.dart';

/// A function of [n] statements with structurally distinct shapes (so the
/// only repeats are the planted ones); [tag] only changes local names.
String _fn(String name, int n, {String tag = 'a', int offset = 0}) {
  const shapes = <String>[
    'total_T += xs.fold<int>(0, (a, b) => a + b);',
    'if (xs.isEmpty) { total_T -= 1; }',
    'for (final x in xs) { total_T ^= x; }',
    'total_T = total_T > 100 ? total_T - 100 : total_T + 3;',
    'xs.sort((a, b) => b.compareTo(a));',
    "print('count: \${xs.length}');",
    'total_T += xs.length.abs();',
    'while (total_T > 1000) { total_T ~/= 2; }',
    'xs.removeWhere((x) => x.isNegative);',
    'final top_T = xs.isEmpty ? 0 : xs.reduce((a, b) => a > b ? a : b);',
  ];
  final b = StringBuffer('int $name(List<int> xs) {\n  var total_$tag = 0;\n');
  for (var i = 0; i < n; i++) {
    b.writeln(
      '  ${shapes[(i + offset) % shapes.length].replaceAll('_T', '_$tag')}',
    );
  }
  b.writeln('  return total_$tag;\n}');
  return b.toString();
}

Future<(int, String, String)> cli(List<String> args) async {
  final o = StringBuffer(), e = StringBuffer();
  final code = await runCli(args, out: o, err: e);
  return (code, o.toString(), e.toString());
}

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('dupdef');
    File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
    Directory(p.join(dir.path, 'lib')).createSync();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  void write(String name, String body) =>
      File(p.join(dir.path, 'lib', name)).writeAsStringSync(body);

  group('CloneOptions defaults', () {
    test(
        '2 for substantial blocks, 3 for small, thresholds 8 statements / 60 tokens',
        () {
      const o = CloneOptions();
      expect(o.minOccurrencesLarge, 2);
      expect(o.minOccurrencesSmall, 3);
      expect(o.largeBlockStatements, 8);
      expect(o.largeBlockTokens, 60);
      expect(o.requiredOccurrences(8, 10), 2);
      expect(o.requiredOccurrences(3, 60), 2);
      expect(o.requiredOccurrences(7, 59), 3);
      expect(CloneOptions.defaults().minOccurrencesLarge, 2);
    });

    test('presets are consistent with plan 03', () {
      expect(CloneOptions.preset('strict').minOccurrencesLarge, 3);
      expect(CloneOptions.preset('strict').minOccurrencesSmall, 3);
      expect(CloneOptions.preset('balanced').minOccurrencesLarge, 2);
      expect(CloneOptions.preset('balanced').minOccurrencesSmall, 3);
      for (final n in ['loose', 'exploratory']) {
        expect(CloneOptions.preset(n).minOccurrencesLarge, 2);
        expect(CloneOptions.preset(n).minOccurrencesSmall, 2);
      }
    });

    test(
        'copyWith(minOccurrences) sets both tiers; explicit tiers win; legacy stays uniform',
        () {
      final o = CloneOptions.defaults().copyWith(minOccurrences: 4);
      expect((o.minOccurrencesLarge, o.minOccurrencesSmall), (4, 4));
      final t = CloneOptions.defaults().copyWith(
        minOccurrences: 4,
        minOccurrencesLarge: 2,
      );
      expect((t.minOccurrencesLarge, t.minOccurrencesSmall), (2, 4));
      final l = CloneOptions.legacy(minOccurrences: 2);
      expect((l.minOccurrencesLarge, l.minOccurrencesSmall), (2, 2));
      expect(CloneOptions.defaults().minOccurrences, 3);
    });
  });

  group('detection', () {
    test(
        'two copies of a substantial block are reported; two copies of a small block are not',
        () async {
      write(
        'a.dart',
        '${_fn('bigA', 9)}\n${_fn('smallA', 3, tag: 'q', offset: 1)}',
      );
      write(
        'b.dart',
        '${_fn('bigB', 9)}\n${_fn('smallB', 3, tag: 'q', offset: 1)}',
      );
      final f = await CloneRunner(jobs: 1)
          .run(root: dir.path, options: CloneOptions.defaults());
      expect(f, isNotEmpty);
      // The small pair does not show up: every finding sits in the big functions.
      expect(
        f.any((x) => (x['snippet'] as String).contains('total_q')),
        isFalse,
      );
      // Raising the large threshold hides the pair; lowering the small one shows the small pair.
      final strict = await CloneRunner(jobs: 1).run(
        root: dir.path,
        options: CloneOptions.defaults().copyWith(minOccurrencesLarge: 3),
      );
      expect(strict, isEmpty);
      final eager = await CloneRunner(jobs: 1).run(
        root: dir.path,
        options: CloneOptions.defaults().copyWith(
          minOccurrencesSmall: 2,
          minStatements: 2,
        ),
      );
      expect(
        eager.any((x) => (x['snippet'] as String).contains('total_q')),
        isTrue,
      );
    });

    test('three copies of a small block are reported', () async {
      for (final n in ['a', 'b', 'c']) {
        write('$n.dart', _fn('small_$n', 3, tag: 'z', offset: 2));
      }
      final f = await CloneRunner(jobs: 1).run(
        root: dir.path,
        options: CloneOptions.defaults().copyWith(
          minStatements: 3,
          largeBlockStatements: 50,
          largeBlockTokens: 5000,
        ),
      );
      expect(f, isNotEmpty);
      expect((f.first['cluster'] as Map)['occurrences'], 3);
    });

    test(
      'findings carry stableId, independence and nested blocks in related',
      () async {
        write('a.dart', _fn('bigA', 9));
        write('b.dart', _fn('bigB', 9));
        final f = await CloneRunner(jobs: 1)
            .run(root: dir.path, options: CloneOptions.defaults());
        final c = f.first['cluster'] as Map<String, dynamic>;
        expect(c['stableId'], startsWith('c_'));
        expect(c.containsKey('independent'), isTrue);
        expect(c['similarityLabel'], isNotEmpty);
      },
    );
  });

  group('option plumbing', () {
    ArgResults parse(List<String> a) {
      final cmd = CoreDupesCommandForTest.parser();
      return cmd.parse(a);
    }

    test('precedence: defaults < config < flags', () {
      const cfg = ScanConfig(
        dupes: <String, Object>{
          'minOccurrencesLarge': 3,
          'similarity': 0.8,
          'minOccurrencesSmall': 4,
        },
      );
      var o = buildCloneOptions(null, cfg);
      expect(
        (o.minOccurrencesLarge, o.minOccurrencesSmall, o.similarity),
        (3, 4, 0.8),
      );
      o = buildCloneOptions(
        parse([
          '--min-occurrences-large',
          '2',
          '--similarity',
          '0.9',
          '--max-gap',
          '5',
        ]),
        cfg,
      );
      expect(
        (o.minOccurrencesLarge, o.minOccurrencesSmall, o.similarity, o.maxGap),
        (2, 4, 0.9, 5),
      );
      o = buildCloneOptions(
        parse(['--preset', 'strict', '--min-occurrences', '5']),
        const ScanConfig(),
      );
      expect(
        (o.preset, o.minOccurrencesLarge, o.minOccurrencesSmall),
        ('strict', 5, 5),
      );
    });

    test('bad values are usage errors', () async {
      write('a.dart', 'void a() {}');
      for (final bad in [
        ['--min-occurrences', '1'],
        ['--similarity', '2'],
        ['--min-tokens', 'x'],
        ['--preset', 'wild'],
        ['--min-occurrences-large', '0'],
        ['--sweep', 'bogus'],
      ]) {
        final r = await cli(['dupes', dir.path, '--no-log', ...bad]);
        expect(r.$1, 2, reason: bad.join(' '));
      }
    });

    test(
      '--engine ulf is reserved with a clear error; classic works',
      () async {
        write('a.dart', 'void a() {}');
        final r = await cli(['dupes', dir.path, '--no-log', '--engine', 'ulf']);
        expect(r.$1, 2);
        expect(r.$3, contains('--engine ulf is not available'));
        expect(
          (await cli(['dupes', dir.path, '--no-log', '--engine', 'classic']))
              .$1,
          0,
        );
        expect((await cli(['dupes', '--help'])).$2, contains('--engine'));
      },
    );

    test('--sweep, --explain-pair and --show-nested run', () async {
      write('a.dart', _fn('bigA', 9));
      write('b.dart', _fn('bigB', 9));
      final sw = await cli([
        'dupes',
        dir.path,
        '--no-log',
        '--sweep',
        '0.7:0.9:0.1',
      ]);
      expect(sw.$1, 0);
      expect(sw.$2, contains('0.'));
      final ex = await cli([
        'dupes',
        dir.path,
        '--no-log',
        '--explain-pair',
        'lib/a.dart:3,lib/b.dart:3',
      ]);
      expect(ex.$1, 0, reason: ex.$3);
      expect(ex.$2, contains('%'));
      final nested = await cli([
        'dupes',
        dir.path,
        '--no-log',
        '--show-nested',
        '--format',
        'json',
        '--preset',
        'loose',
      ]);
      expect(nested.$1, anyOf(0, 1));
      expect(jsonDecode(nested.$2), isA<Map>());
    });

    test(
      'dupes footer names the occurrence rule; repeated-code wording',
      () async {
        write('a.dart', _fn('bigA', 9));
        write('b.dart', _fn('bigB', 9));
        final r = await cli(['dupes', dir.path, '--no-log']);
        expect(r.$1, 1);
        expect(r.$3, contains('repeated-code cluster'));
        expect(
          r.$3,
          contains('2 occurrences for substantial blocks, 3 for small'),
        );
      },
    );

    test('config dupes section feeds `dupes` and `scan --repeated`', () async {
      write('a.dart', _fn('bigA', 9));
      write('b.dart', _fn('bigB', 9));
      File(p.join(dir.path, 'saropa_scan.yaml'))
          .writeAsStringSync('dupes:\n  minOccurrencesLarge: 3\n');
      expect((await cli(['dupes', dir.path, '--no-log'])).$1, 0);
      expect(
        (await cli([
          'dupes',
          dir.path,
          '--no-log',
          '--min-occurrences-large',
          '2',
        ]))
            .$1,
        1,
      );
    });
  });
}

/// Builds the real `dupes` parser for option tests.
class CoreDupesCommandForTest {
  static ArgParser parser() {
    final p = ArgParser();
    CoreDupesCommand().configure(p);
    return p;
  }
}
