import 'dart:convert';
import 'dart:isolate';

import 'package:saropa_scan/src/metrics/metrics.dart';
import 'package:saropa_scan/src/models.dart';
import 'package:test/test.dart';

FunctionMetrics fn(
  String src,
  String name, {
  MetricsConfig config = const MetricsConfig(),
}) {
  final fm = analyzeMetrics(file: 'a.dart', source: src, config: config);
  return fm.functions.firstWhere((f) => f.name == name,
      orElse: () => throw StateError(
          'no $name in ${fm.functions.map((f) => f.name).toList()}'));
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
      final m = fn(src, 'k');
      expect(m.cyclomatic, 2);
      expect(m.cognitive, 1);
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
      final src = 'int s(int x) { switch (x) { ${cases.join(' ')} '
          'default: return 0; } }';
      // 11 members: 1 + 11*0.2 = 3.2 -> 3, +1 for the function.
      expect(fn(src, 's').cyclomatic, 4);
    });

    test('closures are not descended; extended mode opts in constructs', () {
      const src = '''
void l(List<int> xs, bool a) {
  xs.forEach((x) { if (x > 0) {} });
  final r = [if (a) 1, for (final i in xs) i];
  final t = switch (xs.length) { 1 => 1, 2 => 2, _ => 3 };
}''';
      expect(fn(src, 'l').cyclomatic, 1);
      final ext = fn(src, 'l',
          config: MetricsConfig.fromMap(<String, dynamic>{
            'cyclomatic_extended': true,
          }));
      expect(ext.cyclomatic, 1 + 2 + 3);
    });

    test('flat_switch_weight is configurable', () {
      const src = '''
int s(int x) { switch (x) { case 1: return 1; case 2: return 2; } return 0; }''';
      final c = MetricsConfig.fromMap(<String, dynamic>{'flat_switch_weight': 1});
      expect(fn(src, 's', config: c).cyclomatic, 1 + 1 + 2);
    });
  });

  group('cognitive', () {
    test('nesting increments, else-if and else', () {
      const src = '''
void g(List<int> xs, bool a, bool b) {
  if (a) {
    for (final x in xs) {
      if (x > 0 && b) {}
    }
  } else if (b) {
  } else {
  }
  final r = a ? 1 : 2;
}''';
      // if 1, for 2, if 3, && 1, else-if 1, else 1, ternary 1
      expect(fn(src, 'g').cognitive, 10);
    });

    test('boolean operator sequences count once per operator change', () {
      const src = '''
bool h1(bool a, bool b, bool c) => a && b && c;
bool h2(bool a, bool b, bool c) => a && b || c;
int h3(int? a, int? b, int c) => a ?? b ?? c;''';
      expect(fn(src, 'h1').cognitive, 1);
      expect(fn(src, 'h1').cyclomatic, 3);
      expect(fn(src, 'h2').cognitive, 2);
      expect(fn(src, 'h3').cognitive, 1);
      expect(fn(src, 'h3').cyclomatic, 3);
    });

    test('lambdas add nesting but no increment; included in enclosing', () {
      const src = '''
void l(List<int> xs) {
  xs.forEach((x) { if (x > 0) {} });
}''';
      expect(fn(src, 'l').cognitive, 2);
    });

    test('collection if/for nest like statements', () {
      const src = '''
List<int> c(bool a, List<int> xs) => [if (a) for (final i in xs) i];''';
      expect(fn(src, 'c').cognitive, 1 + 2);
    });

    test('switch statement and expression count once, arms free', () {
      const src = '''
int s1(int x) { switch (x) { case 1: return 1; case 2: return 2; } return 0; }
int s2(int x) => switch (x) { 1 => 1, 2 => 2, _ => 3 };''';
      expect(fn(src, 's1').cognitive, 1);
      expect(fn(src, 's2').cognitive, 1);
    });

    test('recursion and labeled break add one each', () {
      const src = '''
int fact(int n) { if (n <= 1) return 1; return n * fact(n - 1); }
void lb() { outer: for (;;) { for (;;) { break outer; } } }''';
      expect(fn(src, 'fact').cognitive, 2);
      expect(fn(src, 'lb').cognitive, 1 + 2 + 1);
    });

    test('catch nests and pattern || counts', () {
      const src = '''
void t(Object o) {
  try {
    if (o is int) {}
  } catch (e) {
    if (o == null) {}
  }
  switch (o) { case int() || double(): break; }
}''';
      // if 1, catch 1, if 2, switch 1, pattern || 1
      expect(fn(src, 't').cognitive, 6);
    });
  });

  group('size metrics', () {
    test('max nesting counts Blocks and resets in closures', () {
      const src = '''
void n(bool a, bool b, bool c) {
  if (a) { if (b) { if (c) {} } }
  void inner() { if (a) { if (b) {} } }
}''';
      expect(fn(src, 'n').maxNesting, 3);
    });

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

    test('statements and returns (closure returns excluded)', () {
      const src = '''
int st(List<int> xs) {
  var a = 1;
  if (a > 0) { a++; }
  xs.map((x) { return x; });
  for (;;) { break; }
  return a;
}''';
      final m = fn(src, 'st');
      // var, if, a++, expr stmt, return(closure), for, break, return
      expect(m.statements, 8);
      expect(m.returns, 1);
    });

    test('parameter counts, required vs optional', () {
      const src = '''
void p(int a, int b, {required int c, int d = 0}) {}
void q({int a = 1, int b = 2, int c = 3, int d = 4, int e = 5, int f = 6}) {}''';
      expect(fn(src, 'p').params, 4);
      expect(fn(src, 'p').requiredParams, 3);
      expect(fn(src, 'q').params, 6);
      expect(fn(src, 'q').requiredParams, 0);
    });

    test('kinds, qualified names and constructors', () {
      const src = '''
class K {
  K(this.a) : b = a > 0 ? 1 : 2;
  K.named() : a = 0, b = 0;
  final int a; final int b;
  int get g => 1;
  set s(int v) {}
  int operator +(int o) => o;
  void m() {}
}
void top() {}''';
      final fm = analyzeMetrics(file: 'a.dart', source: src);
      final kinds = {for (final f in fm.functions) f.name: f.kind};
      expect(kinds['K'], 'constructor');
      expect(kinds['K.named'], 'constructor');
      expect(kinds['K.g'], 'getter');
      expect(kinds['K.s'], 'setter');
      expect(kinds['K.+'], 'operator');
      expect(kinds['K.m'], 'method');
      expect(kinds['top'], 'function');
      expect(fm.functions.firstWhere((f) => f.name == 'K').cyclomatic, 2);
    });

    test('widget build detection', () {
      const src = '''
class W {
  Widget build(BuildContext context) { return Container(); }
  Widget _buildHeader() => Container();
  int buildNumber() => 1;
}''';
      expect(fn(src, 'W.build').isBuild, isTrue);
      expect(fn(src, 'W._buildHeader').isBuild, isTrue);
      expect(fn(src, 'W.buildNumber').isBuild, isFalse);
    });

    test('class member counts follow god-class rules', () {
      final fields = [for (var i = 0; i < 16; i++) 'int f$i = 0;'].join(' ');
      final src = 'class G { static const k = 1; static final j = 2; $fields '
          'int get g => 1; set s(int v) {} void m() {} }';
      final fm = analyzeMetrics(file: 'a.dart', source: src);
      final c = fm.classes.single;
      expect(c.fields, 16);
      expect(c.methods, 1);
      expect(c.members, 2 + 16 + 3);
    });

    test('halstead only when enabled', () {
      const src = 'int h(int a) { return a + a * 2; }';
      expect(fn(src, 'h').halstead, isNull);
      final h = fn(src, 'h',
          config: const MetricsConfig(halstead: true)).halstead!;
      expect(h.totalOperands, greaterThan(3));
      expect(h.distinctOperators, greaterThan(2));
      expect(h.volume, greaterThan(0));
      expect(h.difficulty, greaterThan(0));
    });

    test('syntax errors do not throw', () {
      final fm = analyzeMetrics(
          file: 'a.dart', source: 'void f( { if (x) { ');
      expect(fm.parseErrors, greaterThan(0));
    });
  });

  group('findings and config', () {
    const src = '''
int f(int a) {
  if (a > 0) { if (a > 1) { if (a > 2) { return 1; } } }
  return 0;
}
class X { X copyWith() { if (1 > 0) { if (2 > 1) { } } return this; } }''';

    test('severity comes from info/warning bounds', () {
      final cfg = MetricsConfig.fromMap(<String, dynamic>{
        'cyclomatic': <String, dynamic>{'info': 2, 'warning': 3},
      });
      final fm = analyzeMetrics(file: 'a.dart', source: src, config: cfg);
      final fs = metricsFindings(fm, cfg)
          .where((x) => x.ruleId == 'metrics.cyclomatic')
          .toList();
      expect(fs, hasLength(1));
      expect(fs.single.severity, 'warning'); 
      expect(fs.single.kind, 'metric:cyclomatic');
      expect(fs.single.hash, 'cyclomatic|f');
      expect(fs.single.message, contains('avoid_high_cyclomatic_complexity'));
    });

    test('bare number sets warning and scales info; off disables', () {
      final cfg = MetricsConfig.fromMap(<String, dynamic>{
        'cognitive': 4,
        'nesting': 'off',
        'params': false,
      });
      expect(cfg.cognitive.warning, 4);
      expect(cfg.cognitive.info, lessThan(4));
      expect(cfg.nesting.isOff, isTrue);
      expect(cfg.params.isOff, isTrue);
      final fm = analyzeMetrics(file: 'a.dart', source: src, config: cfg);
      final rules = metricsFindings(fm, cfg).map((f) => f.ruleId).toSet();
      expect(rules, isNot(contains('metrics.nesting')));
    });

    test('defaults match saropa_lints thresholds', () {
      const c = MetricsConfig();
      expect(c.cyclomatic.warning, 15);
      expect(c.nesting.warning, 5);
      expect(c.loc.warning, 100);
      expect(c.params.warning, 5);
      expect(c.classFields.warning, 15);
      expect(c.classMethods.warning, 20);
      expect(c.cyclomatic.severityFor(15), isNot('warning'));
      expect(c.cyclomatic.severityFor(16), 'warning');
      expect(c.excludeNames, contains('copyWith'));
    });

    test('copyWith excluded, records still produced', () {
      final cfg = MetricsConfig.fromMap(<String, dynamic>{
        'cyclomatic': <String, dynamic>{'warning': 1},
      });
      final fm = analyzeMetrics(file: 'a.dart', source: src, config: cfg);
      final names = metricsFindings(fm, cfg)
          .where((f) => f.ruleId == 'metrics.cyclomatic')
          .map((f) => f.snippet);
      expect(names, ['f']);
      expect(fm.functions.any((f) => f.name == 'X.copyWith'), isTrue);
    });

    test('optional-only parameter lists never produce params findings', () {
      const s = 'void q({int a = 1, int b = 2, int c = 3, int d = 4, '
          'int e = 5, int f = 6}) {}';
      final fm = analyzeMetrics(file: 'a.dart', source: s);
      expect(
        metricsFindings(fm, const MetricsConfig())
            .where((f) => f.ruleId == 'metrics.params'),
        isEmpty,
      );
    });

    test('god class and build size findings', () {
      final fields = [for (var i = 0; i < 16; i++) 'int f$i = 0;'].join(' ');
      final body = [for (var i = 0; i < 70; i++) 'print($i);'].join('\n');
      final s = 'class G { $fields }\n'
          'class W { Widget build(BuildContext c) {\n$body\nreturn x; } }';
      final fm = analyzeMetrics(file: 'a.dart', source: s);
      final fs = metricsFindings(fm, const MetricsConfig());
      final god = fs.firstWhere((f) => f.ruleId == 'metrics.godClass');
      expect(god.severity, 'warning');
      final build = fs.firstWhere((f) => f.ruleId == 'metrics.buildSize');
      expect(build.severity, 'info');
      expect(fs.any((f) => f.ruleId == 'metrics.loc'), isFalse);
    });

    test('unknown keys and bad values are reported, not thrown', () {
      final cfg = MetricsConfig.fromMap(<String, dynamic>{
        'bogus': 1,
        'cognitive': 'lots',
      });
      expect(cfg.warnings, hasLength(2));
      expect(cfg.cognitive.warning, 25);
      expect(MetricsConfig.fromMap(null).enabled, isTrue);
      expect(MetricsConfig.fromMap(<String, dynamic>{'enabled': false}).enabled,
          isFalse);
      final fm = analyzeMetrics(file: 'a.dart', source: src);
      expect(
          metricsFindings(
              fm, MetricsConfig.fromMap(<String, dynamic>{'enabled': false})),
          isEmpty);
    });

    test('findings serialize through the shared Finding model', () {
      final cfg = MetricsConfig.fromMap(<String, dynamic>{
        'cyclomatic': <String, dynamic>{'warning': 1},
      });
      final f = metricsFindings(
              analyzeMetrics(file: 'a.dart', source: src, config: cfg), cfg)
          .first;
      final back = Finding.fromJson(
          jsonDecode(jsonEncode(f.toJson())) as Map<String, dynamic>);
      expect(back.fingerprint, f.fingerprint);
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
      final c = index.complexityOf('a.dart', ifs);
      expect(c.cyclomatic, 3);
      expect(c.cognitive, 3);
      expect(c.weight, 6);
      const plain = Range(startLine: 2, startCol: 3, endLine: 2, endCol: 12);
      final p = index.complexityOf('a.dart', plain);
      expect(p.cyclomatic, 1);
      expect(p.cognitive, 0);
    });

    test('whole-function range returns function numbers', () {
      const all = Range(startLine: 1, startCol: 1, endLine: 8, endCol: 2);
      final c = index.complexityOf('a.dart', all);
      expect(c.cyclomatic, 3);
      expect(c.function!.name, 'a');
    });

    test('unknown file or range', () {
      const r = Range(startLine: 1, startCol: 1, endLine: 2, endCol: 1);
      final c = index.complexityOf('nope.dart', r);
      expect(c.isKnown, isFalse);
      expect(c.weight, 1);
    });

    test('top ranks functions', () {
      expect(index.top(1).single.name, 'a');
      expect(index.functionCount, 3);
    });

    test('JSON round trip keeps points and answers identically', () {
      final fm = analyzeMetrics(file: 'a.dart', source: src);
      final back = FileMetrics.fromJson(
          jsonDecode(jsonEncode(fm.toJson())) as Map<String, dynamic>);
      const ifs = Range(startLine: 3, startCol: 3, endLine: 7, endCol: 4);
      expect(MetricsIndex([back]).complexityOf('a.dart', ifs).cognitive, 3);
      expect(fm.toJson(withPoints: false).toString(),
          isNot(contains('points')));
    });

    test('recordPoints false yields no points', () {
      final fm = analyzeMetrics(
          file: 'a.dart', source: src, recordPoints: false);
      expect(fm.functions.every((f) => f.points.isEmpty), isTrue);
    });
  });

  test('results are sendable across isolates', () async {
    final fm = await Isolate.run(() => analyzeMetrics(
          file: 'a.dart',
          source: 'int f(int a) { if (a > 0) { return 1; } return 0; }',
        ));
    expect(fm.functions.single.cyclomatic, 2);
  });
}
