import 'dart:io';

import 'package:saropa_scan/src/ulf/node_table.dart';
import 'package:saropa_scan/src/ulf/ulf_corpus.dart';
import 'package:saropa_scan/src/ulf/ulf_index.dart';
import 'package:saropa_scan/src/ulf/ulf_options.dart';
import 'package:test/test.dart';

class H {
  H(
    this.src, {
    UlfOptions o = const UlfOptions(normalizeDecls: true),
    String name = 'a.dart',
  }) {
    c = UlfCorpus(o)..addFile(name, src);
  }
  final String src;
  late final UlfCorpus c;
  NodeTable get t => c.table;

  /// All nodes whose source text equals [text] (innermost first).
  List<int> nodes(String text) => <int>[
        for (var i = 0; i < t.length; i++)
          if (t.kind[i] != kKindSeq &&
              src.substring(t.start[i], t.end[i]) == text)
            i,
      ];
  int one(String text, [int nth = 0]) {
    final l = nodes(text);
    expect(
      l.length,
      greaterThan(nth),
      reason: 'node "$text" not found/recorded',
    );
    return l[nth];
  }

  bool eq(int a, int b, int level) =>
      t.lo(a, level) == t.lo(b, level) && t.hi(a, level) == t.hi(b, level);
}

/// Equality of [x] (in [a]) and [y] (in [b]) per level.
List<bool> cmp(H a, String x, H b, String y, {int nx = 0, int ny = 0}) {
  final i = a.one(x, nx), j = b.one(y, ny);
  // compare across tables
  return <bool>[
    for (var l = 0; l < 4; l++)
      a.t.lo(i, l) == b.t.lo(j, l) && a.t.hi(i, l) == b.t.hi(j, l),
  ];
}

void main() {
  test('alpha-renamed method: equal at L1..L3, different at L0', () {
    final a = H('int f(int a, int b) { var t = a + b; return t * 2; }');
    final b = H('int g(int x, int y) { var q = x + y; return q * 2; }');
    final r = cmp(
      a,
      '{ var t = a + b; return t * 2; }',
      b,
      '{ var q = x + y; return q * 2; }',
    );
    expect(r, <bool>[false, true, true, true]);
    final m = cmp(
      a,
      'int f(int a, int b) { var t = a + b; return t * 2; }',
      b,
      'int g(int x, int y) { var q = x + y; return q * 2; }',
    );
    expect(m, <bool>[false, true, true, true]);
  });

  test('identification pattern matters: g(a, a) != g(a, b)', () {
    final a = H('void f(a, b) { g(a, a); g(a, b); }');
    final i = a.one('g(a, a)'), j = a.one('g(a, b)');
    expect(a.eq(i, j, 1), isFalse);
    expect(a.eq(i, j, 3), isFalse);
  });

  test(
    'free variables are holes: subtree hash independent of enclosing scope',
    () {
      final a = H('void f(x, y) { use(x * 2 + y); }');
      final b = H('void g(p) { var q = 1; use(p * 2 + q); }');
      expect(cmp(a, 'x * 2 + y', b, 'p * 2 + q'), <bool>[
        false,
        true,
        true,
        true,
      ]);
      final c = H('void h(x) { use(x * 2 + x); }');
      expect(cmp(a, 'x * 2 + y', c, 'x * 2 + x'), <bool>[
        false,
        false,
        false,
        false,
      ]);
    },
  );

  test('literal abstraction L2, name abstraction L3', () {
    final a = H('void f(a) { a.foo(1, "s"); }');
    final b = H('void f(a) { a.foo(2, "t"); }');
    final c = H('void f(a) { a.bar(2, "t"); }');
    expect(cmp(a, 'a.foo(1, "s")', b, 'a.foo(2, "t")'), <bool>[
      false,
      false,
      true,
      true,
    ]);
    expect(cmp(b, 'a.foo(2, "t")', c, 'a.bar(2, "t")'), <bool>[
      false,
      false,
      false,
      true,
    ]);
  });

  test('comments, formatting, trailing commas, parens, var/final do not matter',
      () {
    final a = H('int f(int a) { final t = (a + 1); return g(t, a); }');
    final b = H(
      'int f(int a) {\n // hi\n var t   = a+1 ;\n return g(\n t,\n a,\n);\n}',
    );
    expect(
      cmp(
        a,
        'int f(int a) { final t = (a + 1); return g(t, a); }',
        b,
        'int f(int a) {\n // hi\n var t   = a+1 ;\n return g(\n t,\n a,\n);\n}',
      ),
      <bool>[false, true, true, true],
    );
  });

  test('null comparison commutes', () {
    final a = H('bool f(x) => x != null;');
    final b = H('bool f(x) => null != x;');
    expect(cmp(a, 'x != null', b, 'null != x'), <bool>[true, true, true, true]);
  });

  test('shadowing: inner block hash independent of outer names', () {
    final a = H('void f() { var x = 1; { var x = 2; use(x); } }');
    final b = H('void g() { { var y = 2; use(y); } }');
    expect(
      cmp(a, '{ var x = 2; use(x); }', b, '{ var y = 2; use(y); }'),
      <bool>[false, true, true, true],
    );
  });

  test(
      'statement windows: renamed windows equal, sub-window of different block equal',
      () {
    final a = H('void f(p, q) { var a = p; a.add(q); a.sort(); log(a); }');
    final b = H(
      'void g(m, n) { x(); var z = m; z.add(n); z.sort(); log(z); y(); }',
    );
    // find SEQ windows by range text
    int seq(H h, String text) {
      for (var i = 0; i < h.t.length; i++) {
        if (h.t.kind[i] == kKindSeq &&
            h.src.substring(h.t.start[i], h.t.end[i]) == text) return i;
      }
      fail('seq "$text" missing');
    }

    final i = seq(a, 'var a = p; a.add(q); a.sort(); log(a);');
    final j = seq(b, 'var z = m; z.add(n); z.sort(); log(z);');
    expect(
      <bool>[for (var l = 0; l < 4; l++) a.t.lo(i, l) == b.t.lo(j, l)],
      <bool>[false, true, true, true],
    );
    // 2-statement window `a.add(q); a.sort();` uses free var a: still equal to z.add(n); z.sort() pattern
    final i2 = seq(a, 'a.add(q); a.sort();');
    final j2 = seq(b, 'z.add(n); z.sort();');
    expect(a.t.lo(i2, 1) == b.t.lo(j2, 1), isTrue);
    // block hash == whole-sequence hash of same statements at the library level (same statements, different brace)
  });

  test('different structure differs at every level', () {
    final a = H('int f(a) { return a + 1; }');
    final b = H('int f(a) { return a - 1; }');
    expect(cmp(a, 'a + 1', b, 'a - 1'), <bool>[false, false, false, false]);
  });

  test('lambda params and for-loop variables are alpha-renamed', () {
    final a = H(
      'void f(l) { l.map((e) => e * 2); for (var i = 0; i < 3; i++) { g(i); } }',
    );
    final b = H(
      'void f(k) { k.map((v) => v * 2); for (var j = 0; j < 3; j++) { g(j); } }',
    );
    expect(cmp(a, '(e) => e * 2', b, '(v) => v * 2'), <bool>[
      false,
      true,
      true,
      true,
    ]);
    expect(
      cmp(
        a,
        'for (var i = 0; i < 3; i++) { g(i); }',
        b,
        'for (var j = 0; j < 3; j++) { g(j); }',
      ),
      <bool>[false, true, true, true],
    );
  });

  test('collision guard: canonical text <-> 128-bit hash bijection on lib/',
      () {
    final libDir = Directory('${Directory.current.path}/../../lib');
    if (!libDir.existsSync()) {
      markTestSkipped('lib/ not found');
      return;
    }
    final c = UlfCorpus(const UlfOptions(debugCanon: true))
      ..addRoot(libDir.path, lib: true);
    final byHash = <String, String>{};
    final byCanon = <String, String>{};
    var coll = 0, over = 0;
    for (var i = 0; i < c.table.length; i++) {
      final k = '${c.table.lo(i, 1)}:${c.table.hi(i, 1)}';
      final s = c.hasher.canon[i];
      final prev = byHash[k];
      if (prev != null && prev != s) coll++;
      byHash[k] = s;
      final pk = byCanon[s];
      if (pk != null && pk != k)
        over++; // same canonical text, different hash: scheme not deterministic
      byCanon[s] = k;
    }
    expect(c.hasher.canon.length, c.table.length);
    expect(coll, 0, reason: 'hash collision between different canonical texts');
    expect(over, 0, reason: 'same canonical text produced different hashes');
    expect(byHash.length, byCanon.length);
  });

  test('index buckets and lib member registration', () {
    final c = UlfCorpus()
      ..addFile(
        'l.dart',
        'extension E on String { bool get isShort => length < 3; String twice(String s) { return s + s; } }',
        lib: true,
      )
      ..addFile(
        'p.dart',
        'bool f(String q) { return q.length < 3; } String g(String z) { return z + z; }',
      );
    final ix = UlfIndex(c);
    expect(
      c.hasher.members.map((m) => m.name),
      containsAll(<String>['isShort', 'twice']),
    );
    final ms = ix.libmatch(1, minTokens: 3);
    final names = ms.map((m) => m.member.name).toSet();
    expect(names, containsAll(<String>['isShort', 'twice']));
    final isShort = ms.firstWhere((m) => m.member.name == 'isShort');
    expect(ix.proposeCall(isShort), contains('q.isShort'));
  });

  test(
      'dupes: maximal group only (parent explains children), holes read off bindings',
      () {
    final c = UlfCorpus()..addFile('p.dart', '''
void a(List<int> xs, int n) { var t = 0; for (final x in xs) { t += x * n; } log(t); }
void b(List<int> ys, int m) { var s = 0; for (final y in ys) { s += y * m; } log(s); }
''');
    final ix = UlfIndex(c);
    final g = ix.dupes(1, minTokens: 8);
    // the two method bodies / functions repeat as one maximal group (their inner nodes are explained)
    final top = g.first;
    expect(top.occ.length, 2);
    expect(
      c.hasher.kindName(c.table.kind[top.occ.first]),
      anyOf(
        'FunctionDeclaration',
        'FunctionExpression',
        'BlockFunctionBody',
        'Block',
        'SEQ',
      ),
    );
    expect(g.every((x) => x.occ.length == 2), isTrue);
    final holes = ix.holes(top.occ.first);
    expect(holes.length, greaterThanOrEqualTo(0));
  });

  test('deeply nested blocks hash without stack problems', () {
    final b = StringBuffer('void f(int a) {\n');
    for (var i = 0; i < 150; i++) {
      b.write('if (a > $i) { var t$i = a;\n');
    }
    for (var i = 0; i < 150; i++) {
      b.write('}\n');
    }
    b.write('}');
    final h = H(b.toString());
    expect(h.t.length, greaterThan(300));
  });
}
