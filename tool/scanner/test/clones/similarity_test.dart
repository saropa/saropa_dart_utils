import 'dart:io';
import 'dart:typed_data';

import 'package:saropa_scan/src/clones/clones.dart';
import 'package:test/test.dart';

Directory _tmp(String n) => Directory.systemTemp.createTempSync('sim_$n');

void _w(Directory d, String name, String body) {
  final f = File('${d.path}/$name')..createSync(recursive: true);
  f.writeAsStringSync(body);
}

/// A 12-statement run; [edit] customises individual statements.
String _run(
  String v, {
  Map<int, String> edit = const {},
  List<String> extra = const [],
}) {
  final stmts = <String>[
    'final a$v = xs.length * 3;',
    'print(a$v);',
    'var b$v = a$v + xs.first;',
    'b$v += 7;',
    'print(b$v);',
    'final c$v = b$v.toString();',
    'print(c$v);',
    'final e$v = c$v.length + 9;',
    'print(e$v);',
    'xs.add(e$v);',
    'if (xs.length > 40) { xs.removeLast(); }',
    'print(xs.length);',
  ];
  edit.forEach((i, s) => stmts[i] = s);
  for (final e in extra) {
    stmts.insert(6, e);
  }
  return stmts.map((s) => '  $s').join('\n');
}

String _fn(String name, String body, {String pre = '', String post = ''}) =>
    'void $name(List<int> xs) {\n$pre$body\n$post}\n';

void main() {
  group('options', () {
    test('presets carry the documented knob values', () {
      final s = CloneOptions.preset('strict');
      final b = CloneOptions.preset('balanced');
      final l = CloneOptions.preset('loose');
      final x = CloneOptions.preset('exploratory');
      expect(
        [s.similarity, b.similarity, l.similarity, x.similarity],
        [0.95, 0.85, 0.75, 0.60],
      );
      expect(
        [s.minTokens, b.minTokens, l.minTokens, x.minTokens],
        [60, 40, 30, 20],
      );
      expect(
        [s.minStatements, b.minStatements, l.minStatements, x.minStatements],
        [6, 5, 4, 3],
      );
      expect([s.maxGap, b.maxGap, l.maxGap, x.maxGap], [2, 8, 20, 40]);
      expect(s.crossFileOnly, isTrue);
      expect(l.callOrderSignificant, isFalse);
      expect(() => CloneOptions.preset('nope'), throwsArgumentError);
      expect(
        b.copyWith(similarity: 0.9, includeTests: true).describe(),
        'balanced +2',
      );
    });

    test('size-dependent threshold S_eff(n)', () {
      final o = CloneOptions.preset('balanced');
      expect(
        o.effectiveSimilarity(20),
        closeTo(0.85 + 0.15 * 3 / 4.4721, 1e-3),
      );
      expect(o.effectiveSimilarity(400), closeTo(0.85 + 0.15 * 3 / 20, 1e-3));
      expect(
        o.effectiveSimilarity(20),
        greaterThan(o.effectiveSimilarity(400)),
      );
      expect(CloneOptions.preset('strict').effectiveSimilarity(1), 0.99);
    });
  });

  group('banded LCS', () {
    Int32List l(List<int> x) => Int32List.fromList(x);
    test('ratio, edits and inserted run', () {
      final a = l([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
      final b = l([1, 2, 3, 4, 99, 98, 97, 5, 6, 7, 8, 9, 10]);
      final al = align(a, 0, a.length, b, 0, b.length, floor: 0.6);
      expect(al.lcs, 10);
      expect(al.ratio, closeTo(20 / 23, 1e-9));
      expect(al.maxInsertRun, 3);
      expect(al.edits, 3);
      expect(lcsLength(a, 0, 10, b, 0, 13, floor: 0.6), 10);
    });
    test('a substitution is one edit and not an inserted run', () {
      final a = l([1, 2, 3, 4, 5, 6]);
      final b = l([1, 2, 9, 4, 5, 6]);
      final al = align(a, 0, 6, b, 0, 6, floor: 0.6);
      expect(al.edits, 1);
      expect(al.maxInsertRun, 0);
    });
  });

  group('statement runs with gap tolerance', () {
    test('delete / insert / substitute inside a run still match', () async {
      final d = _tmp('gap');
      addTearDown(() => d.deleteSync(recursive: true));
      _w(
        d,
        'a.dart',
        _fn('fa', _run('A'), pre: '  print(1000);\n  xs.sort();\n'),
      );
      // statement 4 changed, one statement inserted
      _w(
        d,
        'b.dart',
        _fn(
          'fb',
          _run('B', edit: {4: 'print(b2B + 1);'}, extra: ['xs.clear();']),
        ),
      );
      _w(
        d,
        'c.dart',
        _fn(
          'fc',
          _run('C').split('\n').where((s) => !s.contains('print(c')).join('\n'),
        ),
      );
      final (clusters, _) = await CloneRunner(jobs: 1).detectClusters(
        root: d.path,
        minStatements: 6,
        minOccurrences: 3,
        similarity: 0.8,
      );
      expect(clusters, isNotEmpty);
      final c = clusters.first;
      expect(c.distinctFiles, 3);
      expect(c.nearMiss, isTrue);
      expect(c.similarityLabel, matches(RegExp(r'^\d+% \(~\d+ edits\)$')));
    });

    test('decoy statements drawn from unrelated code do not cluster', () async {
      final d = _tmp('decoy');
      addTearDown(() => d.deleteSync(recursive: true));
      for (var f = 0; f < 3; f++) {
        final sb = StringBuffer(
          'void f$f(List<int> xs, Map<String, int> m) {\n',
        );
        for (var i = 0; i < 14; i++) {
          sb.writeln(
            '  m["k${f}_$i"] = xs.length + ${i * (f + 2)} + m.length * $f;',
          );
          sb.writeln('  if (xs.isEmpty) { m.remove("z$f$i"); }');
        }
        sb.writeln('}');
        _w(d, 'f$f.dart', sb.toString());
      }
      final f = await CloneRunner(jobs: 1).run(root: d.path, minOccurrences: 2);
      // identical template statements exist, but each file's run is not a
      // different file's run in any order-preserving way beyond boilerplate
      expect(f.where((m) => m['kind'] == 'near-duplicate'), isEmpty);
    });
  });

  group('subsumption (parent explains child)', () {
    test('3 identical runs inside 3 identical methods: one finding', () async {
      final d = _tmp('sub1');
      addTearDown(() => d.deleteSync(recursive: true));
      for (var i = 0; i < 3; i++) {
        _w(d, 'm$i.dart', _fn('same', _run('Q')));
      }
      final runner = CloneRunner(jobs: 1);
      final (clusters, _) = await runner.detectClusters(root: d.path);
      expect(clusters, hasLength(1));
      expect(clusters.single.blocks.first.kind, BlockKind.function);
      // the run cluster is kept as an explained child, linked not deleted
      expect(runner.lastAll.length, greaterThan(1));
      expect(clusters.single.children, isNotEmpty);
      expect(clusters.single.children.first.parent, same(clusters.single));
      expect(clusters.single.childBlocks, isNotEmpty);
    });

    test('helper also used elsewhere stays independent', () async {
      final d = _tmp('sub2');
      addTearDown(() => d.deleteSync(recursive: true));
      for (var i = 0; i < 2; i++) {
        _w(
          d,
          'm$i.dart',
          _fn('same', _run('Q'), pre: '  print("p$i");\n  print("pp$i");\n'),
        );
      }
      for (var i = 0; i < 5; i++) {
        _w(
          d,
          'h$i.dart',
          _fn(
            'other$i',
            _run('R'),
            pre:
                '  xs.clear();\n  xs.sort();\n  print($i * 31 + xs.length);\n  xs.shuffle();\n',
            post: '  xs.clear();\n  print(xs.length * ${i + 90});\n',
          ),
        );
      }
      final runner = CloneRunner(jobs: 1);
      final (clusters, _) = await runner.detectClusters(
        root: d.path,
        minOccurrences: 2,
      );
      final indep = runner.lastAll.where((c) => c.independent);
      expect(clusters, isNotEmpty);
      // every reported cluster is either a root or independent; none is
      // fully contained in another reported cluster without that flag
      for (final c in clusters) {
        expect(c.parent, isNull);
      }
      expect(indep.every((c) => c.container != null), isTrue);
    });
  });

  group('similarity graph', () {
    test('persists and re-thresholds without rescanning', () async {
      final d = _tmp('graph');
      addTearDown(() => d.deleteSync(recursive: true));
      for (var i = 0; i < 4; i++) {
        _w(
          d,
          'g$i.dart',
          _fn(
            'g$i',
            _run(
              'Z',
              edit: {
                for (var k = 0; k < i * 2; k++)
                  k + 1: 'print(${k + 100 * i} + xs.first);',
              },
            ),
          ),
        );
      }
      final gpath = '${d.path}/.saropa_scan/graph.json';
      final r1 = CloneRunner(jobs: 1);
      final o = CloneOptions.legacy(
        minOccurrences: 2,
        similarity: 0.6,
      ).copyWith(chanceMargin: 0);
      final c1 = await r1.detectClusters(
        root: d.path,
        options: o,
        graphPath: gpath,
      );
      expect(File(gpath).existsSync(), isTrue);
      final g = SimilarityGraph.load(gpath)!;
      expect(g.nodes, isNotEmpty);
      expect(g.floor, closeTo(0.6, 1e-9));
      // pure re-application at a stricter threshold
      final loose = clustersFromGraph(g, o);
      final strict = clustersFromGraph(g, o.copyWith(similarity: 0.97));
      expect(loose.length, greaterThanOrEqualTo(1));
      expect(strict.length, lessThanOrEqualTo(loose.length));
      // second run reads the cache and gives the same clusters
      final r2 = CloneRunner(jobs: 1);
      final c2 = await r2.detectClusters(
        root: d.path,
        options: o,
        graphPath: gpath,
      );
      expect(c2.$1.length, c1.$1.length);
      // sweep from the persisted graph
      final rows = await CloneRunner(jobs: 1).sweep(
        root: d.path,
        from: 0.6,
        to: 0.95,
        step: 0.05,
        options: o,
        graphPath: gpath,
      );
      expect(rows, hasLength(8));
      expect(rows.first.clusters, greaterThanOrEqualTo(rows.last.clusters));
      expect(formatSweep(rows), contains('0.60'));
    });

    test('leader clustering does not chain A~B~C when A!~C', () {
      CloneBlock blk(String f) => CloneBlock(
            file: f,
            kind: BlockKind.function,
            tokStart: 0,
            tokEnd: 100,
            offset: 0,
            end: 100,
            range: const CodeRange(1, 1, 9, 1),
            statementCount: 9,
            blockId: -1,
            windowStart: -1,
          );
      final g = SimilarityGraph(floor: 0.5, buildKey: 'k');
      for (final f in ['a', 'b', 'c']) {
        g.addNode(GraphNode(blk('$f.dart'), 100));
      }
      g.addEdge(GraphEdge(0, 1, 0.97, 3, 1));
      g.addEdge(GraphEdge(1, 2, 0.97, 3, 1));
      // a-c not similar: leader b takes both (b is the medoid)
      final o = const CloneOptions(
        minOccurrencesLarge: 3,
        minOccurrencesSmall: 3,
        similarity: 0.9,
      );
      final cl = clustersFromGraph(g, o);
      expect(cl, hasLength(1));
      expect(cl.single.blocks[cl.single.medoidIndex].file, 'b.dart');
      // with only a-b and c-d style chains and minOccurrences 3, a 4-chain
      g.addNode(GraphNode(blk('d.dart'), 100));
      g.addEdge(GraphEdge(2, 3, 0.97, 3, 1));
      final chain = clustersFromGraph(g, o);
      expect(chain.every((c) => c.occurrences <= 3), isTrue);
    });
  });

  group('explain', () {
    test('reports edits, causes and alternative settings', () {
      final ua = extractFile(
        'a.dart',
        'int f(List<int> xs) {\n  final a = xs.length * 3 + 10;\n  print("hello");\n  return a + xs.first;\n}',
        minStatements: 1,
      )!;
      final ub = extractFile(
        'b.dart',
        'int g(List<int> xs) {\n  final q = xs.length * 3 + 11;\n  print("bye");\n  xs.clear();\n  return q + xs.first;\n}',
        minStatements: 1,
      )!;
      final fa = ua.blocks.firstWhere((b) => b.kind == BlockKind.function);
      final fb = ub.blocks.firstWhere((b) => b.kind == BlockKind.function);
      final e = explainBlocks(
        ua,
        fa,
        ub,
        fb,
        CloneOptions.legacy().copyWith(ignoreLiterals: false, level: 1),
      );
      expect(e.similarity, lessThan(1.0));
      expect(e.literalsDiffer, greaterThanOrEqualTo(1));
      expect(e.insertedRuns, isNotEmpty);
      expect(e.bySetting['literals ignored']!, greaterThan(e.similarity));
      expect(e.label, matches(RegExp(r'^\d+% \(~\d+ edits\)$')));
      expect(e.toText(), contains('literal'));
    });
  });

  group('interest and stable ids', () {
    test('a data table is less interesting than control flow', () {
      final data = extractFile(
        'd.dart',
        'List<int> f() {\n  final x = [1,2,3,4,5,6,7,8,9,10];\n  final y = [1,2,3,4,5,6,7,8,9,10];\n  final z = [1,2,3,4,5,6,7,8];\n  return x;\n}',
        minStatements: 1,
      )!;
      final code = extractFile(
        'c.dart',
        'int f(List<int> xs) {\n  var s = 0;\n  for (final x in xs) {\n    if (x > 3 && x < 90) { s += x.abs(); } else { s -= x.sign; }\n  }\n  return s.clamp(0, xs.length).toInt();\n}',
        minStatements: 1,
      )!;
      double i(FileUnit u) {
        final b = u.blocks.firstWhere((b) => b.kind == BlockKind.function);
        return interestOfBlock(u, b);
      }

      expect(i(code), greaterThan(i(data)));
    });

    test('ids survive edits through member-overlap matching', () async {
      final d = _tmp('ids');
      addTearDown(() => d.deleteSync(recursive: true));
      for (var i = 0; i < 3; i++) {
        _w(d, 'm$i.dart', _fn('same$i', _run('Q')));
      }
      final reg = '${d.path}/reg.json';
      final r1 = CloneRunner(jobs: 1);
      final c1 = (await r1.detectClusters(root: d.path, registryPath: reg)).$1;
      final id1 = c1.single.stableId;
      expect(id1, startsWith('c_'));
      // unrelated edit: another file appears, one member is edited
      _w(d, 'm2.dart', _fn('same2', _run('Q', edit: {3: 'b3Q += 8;'})));
      _w(d, 'extra.dart', _fn('unrelated', 'xs.clear();'));
      final c2 = (await CloneRunner(jobs: 1).detectClusters(
        root: d.path,
        registryPath: reg,
        options: CloneOptions.legacy(similarity: 0.8),
      ))
          .$1;
      expect(c2, isNotEmpty);
      expect(c2.any((c) => c.stableId == id1), isTrue);
      // deterministic
      final c3 = (await CloneRunner(jobs: 1).detectClusters(
        root: d.path,
        registryPath: '${d.path}/other.json',
        options: CloneOptions.legacy(similarity: 0.8),
      ))
          .$1;
      expect(
        c3.map((c) => c.stableId).toList(),
        (await CloneRunner(jobs: 1).detectClusters(
          root: d.path,
          registryPath: '${d.path}/other2.json',
          options: CloneOptions.legacy(similarity: 0.8),
        ))
            .$1
            .map((c) => c.stableId)
            .toList(),
      );
    });
  });

  group('interval tree', () {
    test('finds containing intervals', () {
      final t = IntervalTree<int>([
        (0, 100, 1),
        (10, 20, 2),
        (15, 90, 3),
        (50, 60, 4),
      ]);
      final got = <int>[];
      t.containing(16, 19, got.add);
      expect(got..sort(), [1, 2, 3]);
      final none = <int>[];
      t.containing(95, 120, none.add);
      expect(none, isEmpty);
    });
  });
}
