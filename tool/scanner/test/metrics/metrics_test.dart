import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:saropa_scan/src/clones/clones.dart';
import 'package:saropa_scan/src/metrics/metrics.dart';
import 'package:saropa_scan/src/models.dart';
import 'package:test/test.dart';

FunctionMetrics fn(String src, String name) {
  final fm = analyzeMetrics(file: 'a.dart', source: src);
  return fm.functions.firstWhere(
    (f) => f.name == name,
    orElse: () => throw StateError(
      'no $name in ${fm.functions.map((f) => f.name).toList()}',
    ),
  );
}

void main() {
  group('cyclomatic (saropa_lints definition)', () {
    test('counts if/else-if/&&/||/loops/catch/ternary', () {
      const src = '''
int f(int a, int b) {
  if (a > 0 && b > 0) { return 1; }
  else if (a < 0 || b < 0) { return 2; }
  for (var i = 0; i < a; i++) {}
  while (a > 0) { a--; }
  do { a++; } while (a < 3);
  try {} catch (e) {}
  return a > b ? a : b;
}''';
      expect(fn(src, 'f').cyclomatic, 10);
    });

    test('?? counts, ?. and cascades and await do not', () {
      const src = '''
Future<void> k(A? a, A? b) async {
  await a?.m();
  a?..x()..y();
  var q = a ?? b;
}
class A { void m() {} void x() {} void y() {} }''';
      expect(fn(src, 'k').cyclomatic, 2);
    });

    test('non-flat switch counts each case, default excluded', () {
      const src = '''
int s(int x) {
  switch (x) {
    case 1:
      if (x > 0) { return 1; }
      return 2;
    case 2:
      return 3;
    default:
      return 4;
  }
}''';
      expect(fn(src, 's').cyclomatic, 1 + 2 + 1);
    });

    test('flat dispatch switch uses 0.2 per case and truncates', () {
      final cases = [for (var i = 0; i < 10; i++) 'case $i: return $i;'];
      final src =
          'int s(int x) { switch (x) { ${cases.join(' ')} '
          'default: return 0; } }';
      // 11 members: 1 + 11*0.2 = 3.2 -> 3, +1 for the function.
      expect(fn(src, 's').cyclomatic, 4);
    });

    test('closures and collection if/for are not counted', () {
      const src = '''
void l(List<int> xs, bool a) {
  xs.forEach((x) { if (x > 0) {} });
  final r = [if (a) 1, for (final i in xs) i];
  final t = switch (xs.length) { 1 => 1, 2 => 2, _ => 3 };
}''';
      expect(fn(src, 'l').cyclomatic, 1);
    });
  });

  group('structure and loc', () {
    test('loc ignores blanks/comments and counts multi-line strings', () {
      const src = """
int loc() {
  // comment

  final a = 1; /* c */
  final s = '''
x
y''';
  return a;
}""";
      expect(fn(src, 'loc').loc, 7);
    });

    test('qualified names for methods, constructors, extensions', () {
      const src = '''
class A {
  A() { if (1 > 0) {} }
  A.named() { if (1 > 0) {} }
  int get g { return 1; }
  void m() { print(1); }
  void abstractLike();
}
mixin M { void mm() { print(1); } }
extension E on int { int d() { return this * 2; } }
int top() { return 1; }''';
      final names = analyzeMetrics(
        file: 'a.dart',
        source: src,
      ).functions.map((f) => f.name).toList();
      expect(names, <String>[
        'A',
        'A.named',
        'A.g',
        'A.m',
        'M.mm',
        'E.d',
        'top',
      ]);
    });

    test('syntax errors do not throw', () {
      final fm = analyzeMetrics(file: 'a.dart', source: 'int f( { if (');
      expect(fm.parseErrors, greaterThan(0));
    });
  });

  group('MetricsIndex', () {
    const src = '''
void a(int x) {
  print(1);
  if (x > 0) {
    if (x > 1) {
      print(2);
    }
  }
}

void b() {}
void c(int y) { if (y > 0) {} }''';

    final index = MetricsIndex([analyzeMetrics(file: 'a.dart', source: src)]);

    test('functionAt finds the enclosing function', () {
      const r = Range(startLine: 5, startCol: 7, endLine: 5, endCol: 18);
      expect(index.functionAt('a.dart', r)!.name, 'a');
      const outside = Range(startLine: 9, startCol: 1, endLine: 9, endCol: 2);
      expect(index.functionAt('a.dart', outside), isNull);
      expect(index.functionAt('zzz.dart', r), isNull);
    });

    test('sub-range sums only decision points inside it', () {
      const ifs = Range(startLine: 3, startCol: 3, endLine: 7, endCol: 4);
      expect(index.complexityOf('a.dart', ifs).cyclomatic, 3);
      const plain = Range(startLine: 2, startCol: 3, endLine: 2, endCol: 12);
      expect(index.complexityOf('a.dart', plain).cyclomatic, 1);
    });

    test('whole-function range returns function numbers', () {
      const all = Range(startLine: 1, startCol: 1, endLine: 8, endCol: 2);
      final c = index.complexityOf('a.dart', all);
      expect(c.cyclomatic, 3);
      expect(c.function!.name, 'a');
      expect(c.lines, 8);
    });

    test('weight is 1 + log2(cyclomatic); unknown is 1', () {
      const all = Range(startLine: 1, startCol: 1, endLine: 8, endCol: 2);
      expect(
        index.complexityOf('a.dart', all).weight,
        closeTo(1 + 1.585, 0.01),
      );
      const r = Range(startLine: 1, startCol: 1, endLine: 2, endCol: 1);
      final c = index.complexityOf('nope.dart', r);
      expect(c.isKnown, isFalse);
      expect(c.weight, 1);
    });

    test('JSON round trip keeps points and answers identically', () {
      final fm = analyzeMetrics(file: 'a.dart', source: src);
      final back = FileMetrics.fromJson(
        jsonDecode(jsonEncode(fm.toJson())) as Map<String, dynamic>,
      );
      const ifs = Range(startLine: 3, startCol: 3, endLine: 7, endCol: 4);
      expect(MetricsIndex([back]).complexityOf('a.dart', ifs).cyclomatic, 3);
      expect(
        fm.toJson(withPoints: false).toString(),
        isNot(contains('points')),
      );
    });

    test('recordPoints false yields no points', () {
      final fm = analyzeMetrics(
        file: 'a.dart',
        source: src,
        recordPoints: false,
      );
      expect(fm.functions.every((f) => f.points.isEmpty), isTrue);
    });
  });

  test('results are sendable across isolates', () async {
    final fm = await Isolate.run(
      () => analyzeMetrics(
        file: 'a.dart',
        source: 'int f(int a) { if (a > 0) { return 1; } return 0; }',
      ),
    );
    expect(fm.functions.single.cyclomatic, 2);
  });

  group('clone ranking weight', () {
    // Two families of 3 near-identical functions; the second family branches
    // heavily, so it gains a larger score multiplier than the flat family.
    String flat(int i) =>
        '''
int flat$i(List<int> xs) {
  final out = <int>[];
  final a = xs.length;
  final b = a + 1;
  final c = b + 2;
  final d = c + 3;
  final e = d + 4;
  final f = e + 5;
  final g = f + 6;
  final h = g + 7;
  out.add(h);
  return out.length;
}
''';
    String branchy(int i) =>
        '''
int branchy$i(int a, int b) {
  if (a > 0) { a++; } else { a--; }
  if (b > 0) { b++; } else { b--; }
  if (a > b) { a = b; } else { b = a; }
  if (a == b && a > 1 || b < 0) { a = 0; }
  while (a < 3) { a++; }
  return a > b ? a : b;
}
''';

    late Directory dir;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('metrics_rank');
      for (var i = 0; i < 3; i++) {
        File('${dir.path}/flat$i.dart').writeAsStringSync(flat(i));
        File('${dir.path}/branchy$i.dart').writeAsStringSync(branchy(i));
      }
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test(
      'weight raises complex clusters more; opt-out restores plain score',
      () async {
        final plain = await CloneRunner(jobs: 1).detectClusters(
          root: dir.path,
          minStatements: 3,
          complexityWeight: false,
        );
        final weighted = await CloneRunner(jobs: 1)
            .detectClusters(root: dir.path, minStatements: 3);
        expect(plain.$1, hasLength(2));
        expect(weighted.$1, hasLength(2));
        expect(weighted.$1.map((c) => c.id), <String>[
          'clone-001',
          'clone-002',
        ]);
        double scoreOf(List<CloneCluster> cs, String file) =>
            cs.firstWhere((c) => c.blocks.first.file.startsWith(file)).score;
        // Weights are >= 1, so no score shrinks; the branchy family grows more.
        expect(
          scoreOf(weighted.$1, 'branchy'),
          greaterThan(scoreOf(plain.$1, 'branchy')),
        );
        expect(
          scoreOf(weighted.$1, 'flat'),
          greaterThanOrEqualTo(scoreOf(plain.$1, 'flat')),
        );
        final gainBranchy =
            scoreOf(weighted.$1, 'branchy') / scoreOf(plain.$1, 'branchy');
        final gainFlat =
            scoreOf(weighted.$1, 'flat') / scoreOf(plain.$1, 'flat');
        expect(gainBranchy, greaterThan(gainFlat));
      },
    );

    test('run() exposes complexityWeight, default true', () async {
      final on = await CloneRunner(jobs: 1)
          .run(root: dir.path, minStatements: 3);
      final off = await CloneRunner(jobs: 1)
          .run(root: dir.path, minStatements: 3, complexityWeight: false);
      expect(on, hasLength(off.length));
      double top(List<Map<String, dynamic>> f) =>
          (f.first['cluster'] as Map<String, dynamic>)['score'] as double;
      expect(top(on), greaterThan(top(off)));
    });
  });
}
