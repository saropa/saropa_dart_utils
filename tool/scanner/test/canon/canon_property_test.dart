import 'dart:io';
import 'dart:math';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:saropa_scan/src/canon/canon.dart';
import 'package:saropa_scan/src/canon/engine.dart';
import 'package:test/test.dart';

import 'canon_helpers.dart';

// ------------------------------------------------------------ random programs
class _Gen {
  _Gen(this.r);
  final Random r;

  T pick<T>(List<T> xs) => xs[r.nextInt(xs.length)];

  String intE(int d) {
    if (d <= 0)
      return pick(<String>[
        'a',
        'b',
        '1',
        '0',
        '2',
        'xs.length',
        's.length',
        'k ?? 0',
      ]);
    switch (r.nextInt(9)) {
      case 0:
        return '${intE(d - 1)} + ${intE(d - 1)}';
      case 1:
        return '${intE(d - 1)} * ${intE(d - 1)}';
      case 2:
        return '(${boolE(d - 1)} ? ${intE(d - 1)} : ${intE(d - 1)})';
      case 3:
        return '${intE(d - 1)} - ${intE(d - 1)}';
      case 4:
        return 'g(${intE(d - 1)})';
      default:
        return intE(0);
    }
  }

  String boolE(int d) {
    if (d <= 0) {
      return pick(<String>[
        'f',
        'g1',
        'true',
        'false',
        'n == null',
        'n != null',
        'null != n',
        'xs.isEmpty',
        '!xs.isEmpty',
        'xs.length > 0',
        's.length == 0',
        's.isNotEmpty',
        'f == true',
        'a < b',
        'a >= b',
        'd < e',
        'k == null',
      ]);
    }
    switch (r.nextInt(9)) {
      case 0:
        return '!${boolE(d - 1)}';
      case 1:
        return '(${boolE(d - 1)} && ${boolE(d - 1)})';
      case 2:
        return '(${boolE(d - 1)} || ${boolE(d - 1)})';
      case 3:
        return '!(${boolE(d - 1)} && ${boolE(d - 1)})';
      case 4:
        return '!(a < b)';
      case 5:
        return '!!${boolE(0)}';
      case 6:
        return 'n == null || n.isEmpty';
      case 7:
        return 'xs.any((x) => ${boolE(0)} && x > ${intE(0)})';
      default:
        return boolE(0);
    }
  }

  String strE(int d) {
    if (d <= 0) return pick(<String>['s', "'x'", 'n ?? s', 'n']);
    switch (r.nextInt(5)) {
      case 0:
        return '${boolE(d - 1)} ? ${strE(d - 1)} : ${strE(d - 1)}';
      case 1:
        return "n == null ? 'z' : n";
      case 2:
        return 'n == null ? null : n.trim()';
      default:
        return strE(0);
    }
  }

  String listE(int d) {
    switch (r.nextInt(8)) {
      case 0:
        return 'xs.where((x) => ${boolE(0)}).map((x) => ${intE(1)}).toList()';
      case 1:
        return '[for (final x in xs) if (x > ${intE(0)}) x * 2]';
      case 2:
        return 'List.of(xs)';
      case 3:
        return '[...xs]';
      case 4:
        return 'xs.toList()';
      case 5:
        return 'xs.map((x) => x + ${intE(0)}).toList()';
      default:
        return 'xs';
    }
  }

  String stmt(int d) {
    switch (r.nextInt(12)) {
      case 0:
        return 'if (${boolE(2)}) { return ${intE(2)}; }';
      case 1:
        return 'if (${boolE(2)}) return ${intE(1)}; else return ${intE(1)};';
      case 2:
        return 'final t${r.nextInt(3)} = ${intE(2)};';
      case 3:
        return 'for (final x in xs) { if (${boolE(1)}) return true; }';
      case 4:
        return 'var r${r.nextInt(2)} = <int>[]; for (final x in xs) { if (${boolE(1)}) r${r.nextInt(2)}.add(${intE(1)}); }';
      case 5:
        return 'if (${boolE(1)}) { if (${boolE(1)}) { h(${intE(1)}); } }';
      case 6:
        return 'h(${listE(1)});';
      case 7:
        return 'final q = ${strE(1)};';
      case 8:
        return 'if (n == null) return;';
      default:
        return 'h(${intE(2)});';
    }
  }

  String program() {
    final b = StringBuffer(
      'Object f(int a, int b, double d, double e, String s, String? n, List<int> xs, bool f, bool g1, int? k) {\n',
    );
    final n = 1 + r.nextInt(5);
    for (var i = 0; i < n; i++) {
      b.writeln('  ${stmt(2)}');
    }
    switch (r.nextInt(5)) {
      case 0:
        b.writeln('  final z = ${intE(2)};\n  return z;');
      case 1:
        b.writeln(
          '  var r0 = <int>[]; for (final x in xs) { r0.add(x + 1); }\n  return r0;',
        );
      case 2:
        b.writeln(
          '  for (final x in xs) { if (x > 3) return true; }\n  return false;',
        );
      case 3:
        b.writeln('  return ${boolE(2)};');
      default:
        b.writeln('  return ${listE(1)};');
    }
    b.writeln('}');
    return b.toString();
  }
}

String keyOf(AstNode m, CanonOptions o, {List<Rule>? rules}) {
  final (tree, env, _) = buildTree(m, o);
  final e = CanonEngine(level: o.level, rules: rules ?? o.rules);
  final out = e.run(tree, env);
  expect(e.capHits, 0, reason: 'cap hit');
  return out.key;
}

void checkMember(
  AstNode m,
  CanonLevel level,
  List<Random> shuffles, {
  String? src,
}) {
  final o = CanonOptions(level: level);
  final (tree, env, _) = buildTree(m, o);
  final e1 = CanonEngine(level: level);
  final t1 = e1.run(tree, env);
  expect(e1.capHits, 0, reason: 'cap hit\n$src');
  // idempotence: canon(canon(x)) == canon(x)
  final e2 = CanonEngine(level: level);
  final t2 = e2.run(t1, env);
  expect(t2.key, t1.key, reason: 'not idempotent\n$src');
  expect(
    e2.fireCounts,
    isEmpty,
    reason: 'second run fired rules: ${e2.fireCounts}\n$src',
  );
  // confluence: rule order independent
  for (final rng in shuffles) {
    final order = List<Rule>.of(canonRules)..shuffle(rng);
    final (tr, env2, _) = buildTree(m, o);
    final es = CanonEngine(level: level, rules: order);
    final ts = es.run(tr, env2);
    expect(es.capHits, 0, reason: 'cap hit shuffled\n$src');
    expect(
      ts.key,
      t1.key,
      reason: 'order dependent: ${order.map((r) => r.name).join(',')}\n$src',
    );
  }
}

void main() {
  for (final level in <CanonLevel>[CanonLevel.cl1, CanonLevel.cl2]) {
    test(
      'random programs (seed 20260101) idempotent + confluent at ${level.name}',
      () {
        final g = _Gen(Random(20260101));
        for (var i = 0; i < 400; i++) {
          final src = g.program();
          final ms = membersOf(src);
          expect(ms, isNotEmpty);
          checkMember(
              ms.first,
              level,
              <Random>[
                Random(i),
                Random(i + 1000),
                Random(i + 2000),
              ],
              src: src);
        }
      },
    );
  }

  test('random programs: canonical result is deterministic', () {
    final g = _Gen(Random(7));
    for (var i = 0; i < 50; i++) {
      final src = g.program();
      expect(text(src, CanonLevel.cl2), text(src, CanonLevel.cl2));
    }
  });

  test(
    'repo lib/: every function idempotent + confluent at CL2, no cap hits',
    () {
      final dir = Directory('../../lib');
      if (!dir.existsSync()) {
        markTestSkipped('no ../../lib');
        return;
      }
      final files = dir
          .listSync(recursive: true, followLinks: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      var n = 0;
      var fired = 0;
      final rng = Random(5);
      for (var i = 0; i < files.length; i += 2) {
        final src = files[i].readAsStringSync();
        for (final m in membersOf(src)) {
          checkMember(
              m,
              CanonLevel.cl2,
              <Random>[
                Random(rng.nextInt(1 << 30)),
              ],
              src: files[i].path);
          n++;
          if (canonicalizeMember(
                m,
                options: const CanonOptions(level: CanonLevel.cl2),
              ).fired !=
              0) fired++;
        }
      }
      expect(n, greaterThan(100));
      // ignore: avoid_print
      print(
        'lib/ sample: $n members checked, $fired with at least one rule fired',
      );
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test('rule orders: every rule alone is idempotent on its own output', () {
    final g = _Gen(Random(99));
    for (var i = 0; i < 100; i++) {
      final src = g.program();
      final m = membersOf(src).first;
      for (final r in canonRules) {
        final o = CanonOptions(level: CanonLevel.cl2, rules: <Rule>[r]);
        final (tree, env, _) = buildTree(m, o);
        final e = CanonEngine(level: CanonLevel.cl2, rules: <Rule>[r]);
        final t1 = e.run(tree, env);
        final t2 = CanonEngine(
          level: CanonLevel.cl2,
          rules: <Rule>[r],
        ).run(t1, env);
        expect(t2.key, t1.key, reason: 'rule ${r.name}\n$src');
      }
    }
  });
}
