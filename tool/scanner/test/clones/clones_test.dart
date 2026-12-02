import 'dart:io';
import 'dart:math';

import 'package:saropa_scan/src/clones/clones.dart';
import 'package:test/test.dart';

String get _fixtures {
  final fromScript = Platform.script.resolve('../fixtures/clones').toFilePath();
  for (final c in <String>[
    fromScript,
    'test/fixtures/clones',
    'tool/scanner/test/fixtures/clones',
  ]) {
    if (Directory(c).existsSync()) return c;
  }
  throw StateError('fixtures not found from ${Directory.current.path}');
}

Directory _tmp(String name) => Directory.systemTemp.createTempSync(name);

void _w(Directory d, String rel, String content) {
  final f = File('${d.path}/$rel')..createSync(recursive: true);
  f.writeAsStringSync(content);
}

void main() {
  group('globToRegExp', () {
    test('matches', () {
      expect(globToRegExp('**/build/**').hasMatch('a/build/x.dart'), isTrue);
      expect(globToRegExp('**/*.g.dart').hasMatch('lib/a.g.dart'), isTrue);
      expect(globToRegExp('**/*.g.dart').hasMatch('a.g.dart'), isTrue);
      expect(globToRegExp('lib/*.dart').hasMatch('lib/a/b.dart'), isFalse);
    });
  });

  group('hashing', () {
    test('winnow selects subset and is deterministic', () {
      final toks = List<String>.generate(100, (i) => 't${i % 17}');
      final a = winnow(toks);
      expect(a, isNotEmpty);
      expect(a.length, lessThan(100));
      expect(winnow(toks), a);
      expect(winnow(['a', 'b']), isEmpty);
    });
  });

  group('normalization', () {
    FileUnit unit(String src) => extractFile('x.dart', src, minStatements: 2)!;

    test('names, comments, spacing and types ignored', () {
      final a = unit('''
int f(int a) {
  final x = a + 1; // c
  return x;
}''');
      final b = unit('''
int g(int zz) {
  var   yy = zz+1;
  /* block */ return yy;
}''');
      final fa = a.blocks.firstWhere((b) => b.kind == BlockKind.function);
      final fb = b.blocks.firstWhere((b) => b.kind == BlockKind.function);
      expect(fa.exactHash, fb.exactHash);
    });

    test('literals differ exactly but not structurally', () {
      final a = unit('int f(int a) {\n a = a + 1;\n return a;\n}');
      final b = unit('int f(int a) {\n a = a + 2;\n return a;\n}');
      final fa = a.blocks.firstWhere((b) => b.kind == BlockKind.function);
      final fb = b.blocks.firstWhere((b) => b.kind == BlockKind.function);
      expect(fa.exactHash, isNot(fb.exactHash));
      expect(fa.structHash, fb.structHash);
    });

    test('different operators differ', () {
      final a = unit('int f(int a) {\n a = a + 1;\n return a;\n}');
      final b = unit('int f(int a) {\n a = a - 1;\n return a;\n}');
      expect(a.blocks.first.structHash, isNot(b.blocks.first.structHash));
    });
  });

  group('fixtures', () {
    test('Type-1/2 functions cluster with inferred parameters', () async {
      final runner = CloneRunner(jobs: 1);
      final (clusters, _) = await runner.detectClusters(
        root: '$_fixtures/type12',
      );
      expect(clusters, hasLength(1));
      final c = clusters.single;
      expect(c.nearMiss, isFalse);
      expect(c.occurrences, 3);
      expect(c.distinctFiles, 3);
      expect(c.blocks.first.kind, BlockKind.function);
      final s = c.suggestion!;
      final byValue = {for (final p in s.parameters) p.values.join(','): p};
      expect(byValue.keys, contains("'!',  '?',  '#'".replaceAll('  ', '')));
      expect(s.parameters.any((p) => p.type == 'int'), isTrue);
      expect(s.parameters.any((p) => p.type == 'String'), isTrue);
      expect(s.signature, contains('List<String> input'));
      expect(s.signature, contains('int takeArg'));
      expect(s.body, startsWith('{'));
      expect(s.body, contains('take('));
    });

    test('findings follow the contract shape', () async {
      final f = await CloneRunner(jobs: 1).run(root: '$_fixtures/type12');
      expect(f, hasLength(3));
      for (final m in f) {
        expect(m['kind'], 'duplicate');
        expect(m['ruleId'], 'clone.duplicate');
        expect(m['file'], isA<String>());
        final r = m['range'] as Map;
        expect(r['startLine'], greaterThanOrEqualTo(1));
        expect(r['startCol'], greaterThanOrEqualTo(1));
        expect((m['related'] as List), hasLength(greaterThanOrEqualTo(2)));
        expect(m['severity'], anyOf('info', 'warning'));
        expect(m['hash'], isA<String>());
        expect((m['cluster'] as Map)['suggestion'], isA<Map>());
      }
    });

    test('distractors produce no clusters', () async {
      final f = await CloneRunner(jobs: 1)
          .run(root: '$_fixtures/distractors', minOccurrences: 2);
      expect(f, isEmpty);
    });

    test('repeated expressions are found', () async {
      final f = await CloneRunner(jobs: 1).run(
        root: '$_fixtures/expr',
        options: CloneOptions.legacy(minStatements: 6)
            .copyWith(minExpressionTokens: 0),
      );
      expect(f, isNotEmpty);
      expect((f.first['cluster'] as Map)['blockKind'], 'expression');
    });

    test('exclude globs work', () async {
      final f = await CloneRunner(jobs: 1)
          .run(root: '$_fixtures/type12', exclude: ['**/b.dart']);
      expect(f, isEmpty); // only 2 left < minOccurrences 3
    });

    test('min-occurrences respected', () async {
      final f = await CloneRunner(jobs: 1)
          .run(root: '$_fixtures/type12', minOccurrences: 4);
      expect(f, isEmpty);
    });
  });

  group('statement windows', () {
    test('overlapping windows merge into one run', () async {
      final d = _tmp('win');
      addTearDown(() => d.deleteSync(recursive: true));
      String body(String v) => '''
void f$v(List<int> xs) {
  final a = xs.length;
  print(a);
  var b = a * 2;
  b += 3;
  print(b);
  final c = b.toString();
  print(c);
  final e = c.length + 7;
  print(e);
}
''';
      for (final v in ['A', 'B', 'C']) {
        // wrap the duplicated region inside differently-shaped functions
        _w(d, '$v.dart', '''
int other$v(int q) {
  q++;
  return q;
}
${body(v).replaceFirst('void f$v', 'void g$v')}
''');
      }
      final (clusters, _) =
          await CloneRunner(jobs: 1).detectClusters(root: d.path);
      // function-level cluster subsumes the windows
      expect(clusters, hasLength(1));
      expect(clusters.single.blocks.first.kind, BlockKind.function);
    });

    test('run of windows inside differing functions merges', () async {
      final d = _tmp('win2');
      addTearDown(() => d.deleteSync(recursive: true));
      const region = '''
  final a = xs.length;
  print(a);
  var b = a * 2;
  b += 3;
  print(b);
  final c = b.toString();
  print(c);
  final e = c.length + 7;
  print(e);
''';
      for (var i = 0; i < 3; i++) {
        _w(d, 'f$i.dart', '''
void fn$i(List<int> xs) {
${'  var pre$i = $i;\n  pre$i += ${i + 5};\n' * 1}  print(xs.length * $i * 31);
  ${'doSomething$i(xs);\n  ' * (i + 1)}
$region
  print('tail$i');
  helper${i}Special(pre$i);
}
''');
      }
      final (clusters, _) = await CloneRunner(jobs: 1)
          .detectClusters(root: d.path, minStatements: 6);
      final win = clusters.where(
        (c) => c.blocks.first.kind == BlockKind.statements,
      );
      expect(win, hasLength(1));
      // merged run is longer than the min window of 6 statements
      expect(win.single.blocks.first.statementCount, greaterThan(6));
    });
  });

  group('near-miss (Type-3)', () {
    String fn(String name, {String? extra}) {
      final sb = StringBuffer('int $name(List<int> items) {\n');
      for (var i = 0; i < 30; i++) {
        sb.writeln(
          '  final v$i = items[$i % items.length] * ${i + 2} + ${i}00;',
        );
        sb.writeln('  if (v$i > $i) { items.add(v$i - 1); }');
        if (extra != null && i == 15) sb.writeln(extra);
      }
      sb.writeln('  return items.length;');
      sb.writeln('}');
      return sb.toString();
    }

    test('one inserted statement still clusters', () async {
      final d = _tmp('t3');
      addTearDown(() => d.deleteSync(recursive: true));
      _w(d, 'a.dart', fn('alpha'));
      _w(d, 'b.dart', fn('beta', extra: '  items.removeLast();'));
      _w(d, 'c.dart', fn('gamma', extra: '  items.removeAt(0);'));
      final f = await CloneRunner(jobs: 1).run(root: d.path, similarity: 0.6);
      final near = f.where((m) => m['kind'] == 'near-duplicate').toList();
      expect(near, hasLength(3));
      expect(
        (near.first['related'] as List),
        hasLength(greaterThanOrEqualTo(2)),
      ); // siblings first, then nested blocks
      expect(near.first['confidence'], greaterThanOrEqualTo(0.6));
    });

    test('unrelated functions do not cluster', () async {
      final d = _tmp('t3n');
      addTearDown(() => d.deleteSync(recursive: true));
      final rnd = Random(1);
      for (var f = 0; f < 4; f++) {
        final sb = StringBuffer('int fn$f(List<int> xs) {\n');
        for (var i = 0; i < 20; i++) {
          sb.writeln(
            '  xs.${['add', 'remove', 'indexOf', 'contains'][rnd.nextInt(4)]}'
            '(xs.length ${[
              '+',
              '-',
              '*',
              '~/'
            ][rnd.nextInt(4)]} ${rnd.nextInt(9) + 1});',
          );
          if (rnd.nextBool()) sb.writeln('  if (xs.isEmpty) { return $i; }');
          if (rnd.nextBool()) {
            sb.writeln('  for (final q in xs) { q.toString(); }');
          }
        }
        sb.writeln('  return 0;\n}');
        _w(d, 'f$f.dart', sb.toString());
      }
      final f = await CloneRunner(jobs: 1).run(root: d.path);
      expect(f.where((m) => m['kind'] == 'near-duplicate'), isEmpty);
    });
  });

  group('ranking', () {
    test('more occurrences / spread rank higher', () async {
      final d = _tmp('rank');
      addTearDown(() => d.deleteSync(recursive: true));
      String fn(String n, String op) => '''
int $n(List<int> xs) {
  var s = 0;
  for (final x in xs) {
    s = s $op x;
  }
  final r = s * 2;
  print(r);
  print('x');
  return r;
}
''';
      for (var i = 0; i < 6; i++) {
        _w(d, 'big$i.dart', fn('big$i', '+'));
      }
      for (var i = 0; i < 3; i++) {
        _w(d, 'small$i.dart', fn('small$i', '-'));
      }
      final (clusters, _) =
          await CloneRunner(jobs: 1).detectClusters(root: d.path);
      expect(clusters, hasLength(2));
      expect(clusters.first.occurrences, 6);
      expect(clusters.first.score, greaterThan(clusters.last.score));
      expect(clusters.first.id, 'clone-001');
    });
  });

  group('benchmark', tags: ['slow'], () {
    test(
      '5k-file synthetic tree scales (inverted index, no all-pairs)',
      () async {
        final d = _tmp('bench');
        addTearDown(() => d.deleteSync(recursive: true));
        const files = 5000;
        final rnd = Random(42);
        // Each file: one unique function (distinct structure) plus, for 1 in 10
        // files, a shared clone template. Unique functions share common tokens
        // but must not trigger pairwise work.
        const ops = ['+', '-', '*', '%'];
        const calls = ['add', 'remove', 'contains', 'indexOf', 'insert'];
        for (var i = 0; i < files; i++) {
          final sb = StringBuffer();
          sb.writeln('int unique$i(List<int> xs) {');
          for (var j = 0; j < 8; j++) {
            final c = calls[rnd.nextInt(calls.length)];
            final o = ops[rnd.nextInt(ops.length)];
            sb.writeln(
              '  xs.$c(xs.length $o ${rnd.nextInt(97)} $o '
              'xs.first $o ${rnd.nextInt(5)});',
            );
            if (rnd.nextInt(3) == 0) {
              sb.writeln('  if (xs.isEmpty) { xs.clear(); }');
            }
            if (rnd.nextInt(4) == 0) {
              sb.writeln('  for (final q in xs) { q.abs(); }');
            }
          }
          sb.writeln('  return xs.length;\n}');
          if (i % 10 == 0) {
            sb.writeln('''
String shared$i(String s, int n) {
  final t = s.trim();
  final u = t.toUpperCase();
  final p = u.padLeft(n + ${i % 7}, '-');
  print(p);
  final q = p.substring(1);
  print(q);
  return q;
}''');
          }
          if (i % 25 == 3) {
            // Type-3 family: same 24-statement body, one random extra line.
            sb.writeln('int fam$i(List<int> xs) {');
            for (var j = 0; j < 24; j++) {
              sb.writeln('  xs.add(xs.length * $j + xs.first - $i);');
              sb.writeln('  if (xs.length > $j) { xs.removeLast(); }');
              if (j == i % 24) sb.writeln('  xs.extra$i();');
            }
            sb.writeln('  return xs.length;\n}');
          }
          _w(d, 'pkg${i % 50}/f$i.dart', sb.toString());
        }
        final jobs = int.tryParse(
          Platform.environment['CLONE_BENCH_JOBS'] ?? '',
        );
        final runner = CloneRunner(jobs: jobs ?? 2);
        final sw = Stopwatch()..start();
        final f = await runner.run(root: d.path, similarity: 0.6);
        sw.stop();
        final st = runner.stats;
        // ignore: avoid_print
        print(
          'bench: files=${st.files} blocks=${st.blocks} '
          'extract=${st.extract.inMilliseconds}ms '
          'cluster=${st.cluster.inMilliseconds}ms '
          'pairs=${st.candidatePairs} clusters=${st.clusters} '
          'findings=${f.length} total=${sw.elapsedMilliseconds}ms',
        );
        expect(st.files, files);
        // 500 shared functions found as one Type-2 cluster.
        final big = f.where(
          (m) => (m['cluster'] as Map)['occurrences'] == files ~/ 10,
        );
        expect(big, isNotEmpty);
        expect(f.where((m) => m['kind'] == 'near-duplicate'), isNotEmpty);
        expect(st.candidatePairs, greaterThan(0));
        // Candidate pairs stay far below n^2 / 2.
        expect(st.candidatePairs, lessThan(files * files ~/ 20));
        expect(sw.elapsed, lessThan(const Duration(minutes: 4)));
      },
      timeout: const Timeout(Duration(minutes: 8)),
    );
  });
}
