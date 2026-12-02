import 'package:saropa_scan/src/canon/canon.dart';
import 'package:saropa_scan/src/clones/block_normalizer.dart';
import 'package:saropa_scan/src/normalize/normalize.dart';
import 'package:test/test.dart';

import 'canon_helpers.dart';

/// Golden pair: equal hashes at [level], different at the level below.
void golden(String name, CanonLevel level, String a, String b) {
  test('golden: $name', () {
    final below = CanonLevel.values[level.n - 1];
    expect(
      hashAt(a, level),
      hashAt(b, level),
      reason: '${text(a, level)}\n${text(b, level)}',
    );
    expect(
      hashAt(a, below),
      isNot(hashAt(b, below)),
      reason: 'already equal at $below',
    );
  });
}

void neverEqual(String name, CanonLevel level, String a, String b) {
  test('negative twin: $name', () {
    expect(hashAt(a, level), isNot(hashAt(b, level)), reason: text(a, level));
    // also at the stub levels, which apply the CL2 rules
    expect(hashAt(a, CanonLevel.cl4), isNot(hashAt(b, CanonLevel.cl4)));
  });
}

void main() {
  group('CL0 is untouched', () {
    test('blockNormalizerFor(cl0) is the default normalizer', () {
      expect(blockNormalizerFor(CanonLevel.cl0), isA<DefaultBlockNormalizer>());
    });
    test('normalizeSource default == explicit cl0', () {
      const src =
          'int f(int? n) { if (n != null) { return n; } else { return 0; } }';
      final a = normalizeSource(src).tokens.map((t) => t.text).toList();
      final b = normalizeSource(
        src,
        options: const NormalizeOptions(canon: CanonLevel.cl0),
      ).tokens.map((t) => t.text).toList();
      expect(b, a);
    });
  });

  group('golden pairs CL1', () {
    golden(
      '1 coalesce (if/else return vs ??)',
      CanonLevel.cl1,
      'int f(int? n) { if (n != null) { return n; } else { return 0; } }',
      'int f(int? n) { return n ?? 0; }',
    );
    golden(
      '1b coalesce (ternary vs ??)',
      CanonLevel.cl1,
      'int f(int? n) => n == null ? 0 : n;',
      'int f(int? n) => n ?? 0;',
    );
    golden(
      '2 null-aware (guard return vs ?.)',
      CanonLevel.cl1,
      'String? f(String? s) { if (s == null) return null; return s.trim(); }',
      'String? f(String? s) { return s?.trim(); }',
    );
    golden(
      '3 IsNullOrEmpty (|| vs ?. ??)',
      CanonLevel.cl1,
      'bool f(String? s) { return s == null || s.isEmpty; }',
      'bool f(String? s) { return s?.isEmpty ?? true; }',
    );
    golden(
      '3b NonEmpty (&& vs ?. ??)',
      CanonLevel.cl1,
      'bool f(List<int>? s) => s != null && s.isNotEmpty;',
      'bool f(List<int>? s) => s?.isNotEmpty ?? false;',
    );
    golden(
      '4 emptiness (!isEmpty vs length > 0)',
      CanonLevel.cl1,
      'bool f(List<int> l) => !l.isEmpty;',
      'bool f(List<int> l) => l.length > 0;',
    );
    golden(
      '4b emptiness (isNotEmpty vs length != 0)',
      CanonLevel.cl1,
      'bool f(String l) => l.isNotEmpty;',
      'bool f(String l) => l.length != 0;',
    );
    golden(
      '5 bool return (if-return vs expression)',
      CanonLevel.cl1,
      'bool f(int a) { if (a > 3) return true; return false; }',
      'bool f(int a) { return a > 3; }',
    );
    golden(
      '6 == true / !!',
      CanonLevel.cl1,
      'bool f(bool x) => x == true;',
      'bool f(bool x) => !!x;',
    );
    golden(
      '7 De Morgan',
      CanonLevel.cl1,
      'bool f(bool a, bool b) => !(a && !b);',
      'bool f(bool a, bool b) => !a || b;',
    );
    golden(
      '8 !(x<y) on int',
      CanonLevel.cl1,
      'bool f(int x, int y) => !(x < y);',
      'bool f(int x, int y) => x >= y;',
    );
    golden(
      '9 null-first orientation',
      CanonLevel.cl1,
      'bool f(Object? a) => null != a;',
      'bool f(Object? a) => a != null;',
    );
    golden(
      '10 nested-if merge',
      CanonLevel.cl1,
      'void f(bool a, bool b) { if (a) { if (b) { g(); } } }',
      'void f(bool a, bool b) { if (a && b) { g(); } }',
    );
    golden(
      '11 list copies',
      CanonLevel.cl1,
      'List<int> f(List<int> x) => List.of(x);',
      'List<int> f(List<int> x) => [...x];',
    );
    golden(
      '11b toList copy',
      CanonLevel.cl1,
      'List<int> f(List<int> x) => x.toList();',
      'List<int> f(List<int> x) => [...x];',
    );
    golden(
      '12 expression body vs block + braces',
      CanonLevel.cl1,
      'int f(int a) { if (a > 1) return 2; return 3; }',
      'int f(int a) => a > 1 ? 2 : 3;',
    );
    golden(
      '13 constant folding',
      CanonLevel.cl1,
      'int f() => 1 + 2;',
      'int f() => 3;',
    );
    golden(
      '14 extension vs static call',
      CanonLevel.cl1,
      'extension StrX on String { String twice() => this + this; }\n'
          'String f(String s) => StrX.twice(s);',
      'extension StrX on String { String twice() => this + this; }\n'
          'String f(String s) => s.twice();',
    );
  });

  group('golden pairs CL2', () {
    golden(
      'collect: loop == collection-for',
      CanonLevel.cl2,
      'List<int> f(List<int> xs) { var r = <int>[]; for (final x in xs) { if (x > 0) r.add(x * 2); } return r; }',
      'List<int> f(List<int> xs) => [for (final x in xs) if (x > 0) x * 2];',
    );
    golden(
      'collect: where/map/toList == collection-for',
      CanonLevel.cl2,
      'List<int> f(List<int> xs) => xs.where((x) => x > 0).map((x) => x * 2).toList();',
      'List<int> f(List<int> xs) => [for (final x in xs) if (x > 0) x * 2];',
    );
    golden(
      'collect: map only, renamed binder',
      CanonLevel.cl2,
      'List<int> f(List<int> xs) => xs.map((e) => e + 1).toList();',
      'List<int> f(List<int> ys) { final r = <int>[]; for (final y in ys) { r.add(y + 1); } return r; }',
    );
    golden(
      'any: loop == any',
      CanonLevel.cl2,
      'bool f(List<int> xs) { for (final x in xs) { if (x > 3) return true; } return false; }',
      'bool f(List<int> xs) => xs.any((x) => x > 3);',
    );
    golden(
      'every: loop == every == !any',
      CanonLevel.cl2,
      'bool f(List<int> xs) { for (final x in xs) { if (x < 0) return false; } return true; }',
      'bool f(List<int> xs) => !xs.any((x) => x < 0);',
    );
    golden(
      'temp then return',
      CanonLevel.cl2,
      'int f(int a) { final t = a * 2 + 1; return t; }',
      'int f(int a) { return a * 2 + 1; }',
    );
    golden(
      'commutative int + (literal right)',
      CanonLevel.cl2,
      'int f(int a, int b) => a * b + 1;',
      'int f(int a, int b) => 1 + a * b;',
    );
    neverEqual(
      'commutative needs proven numeric types (field of unknown type)',
      CanonLevel.cl2,
      'int f(int a) => a * count;',
      'int f(int a) => count * a;',
    );
    golden(
      'literal on the right (numeric ==)',
      CanonLevel.cl2,
      'bool f(int a) => 3 == a;',
      'bool f(int a) => a == 3;',
    );
    golden(
      'relational flip 0 < a',
      CanonLevel.cl2,
      'bool f(int a) => 0 < a;',
      'bool f(int a) => a > 0;',
    );
    golden(
      'relational flip a > b',
      CanonLevel.cl2,
      'bool f(int a, int b) => a > b;',
      'bool f(int a, int b) => b < a;',
    );
  });

  group('negative twins', () {
    neverEqual(
      'lazy Iterable (no toList) is not an eager collection-for',
      CanonLevel.cl2,
      'Iterable<int> f(List<int> xs) => xs.where((x) => x > 0).map((x) => x * 2);',
      'List<int> f(List<int> xs) => [for (final x in xs) if (x > 0) x * 2];',
    );
    neverEqual(
      'toList(growable: false) is not a collection-for',
      CanonLevel.cl2,
      'List<int> f(List<int> xs) => xs.map((x) => x * 2).toList(growable: false);',
      'List<int> f(List<int> xs) => [for (final x in xs) x * 2];',
    );
    neverEqual(
      'reduce differs from loop accumulate (empty input)',
      CanonLevel.cl2,
      'int f(List<int> xs) => xs.reduce((a, b) => a + b);',
      'int f(List<int> xs) { var s = 0; for (final x in xs) { s += x; } return s; }',
    );
    neverEqual(
      'String + is not commutative',
      CanonLevel.cl2,
      'String f(String a, String b) => a + b;',
      'String f(String a, String b) => b + a;',
    );
    neverEqual(
      'List + is not commutative',
      CanonLevel.cl2,
      'List<int> f(List<int> a, List<int> b) => a + b;',
      'List<int> f(List<int> a, List<int> b) => b + a;',
    );
    neverEqual(
      'NaN: !(x<y) on double is not x>=y',
      CanonLevel.cl2,
      'bool f(double x, double y) => !(x < y);',
      'bool f(double x, double y) => x >= y;',
    );
    neverEqual(
      'NaN: unknown operand types are not flipped',
      CanonLevel.cl2,
      'bool f(x, y) => !(x < y);',
      'bool f(x, y) => x >= y;',
    );
    neverEqual(
      'short-circuit with side effects (&&)',
      CanonLevel.cl2,
      'bool f(bool a) => g() && a;',
      'bool f(bool a) => a && g();',
    );
    neverEqual(
      'short-circuit (||)',
      CanonLevel.cl2,
      'bool f(bool a, bool b) => a || b;',
      'bool f(bool a, bool b) => b || a;',
    );
    neverEqual(
      'impure operand order for numeric +',
      CanonLevel.cl2,
      'int f(int a) => g() + a;',
      'int f(int a) => a + g();',
    );
    neverEqual(
      'unknown receiver length is not isNotEmpty',
      CanonLevel.cl2,
      'bool f(x) => x.length > 0;',
      'bool f(x) => x.isNotEmpty;',
    );
    neverEqual(
      'x == true on bool? is not x',
      CanonLevel.cl2,
      'bool f(bool? x) => x == true;',
      'bool f(bool? x) => x ?? false;',
    );
    neverEqual(
      'null-aware on a property chain (getter re-evaluated)',
      CanonLevel.cl2,
      'String? f(A a) => a.b == null ? null : a.b.m();',
      'String? f(A a) => a.b?.m();',
    );
    neverEqual(
      'temp used twice stays',
      CanonLevel.cl2,
      'int f(int a) { final t = g(a); h(t); return t; }',
      'int f(int a) { h(g(a)); return g(a); }',
    );
    neverEqual(
      'different filter predicate',
      CanonLevel.cl2,
      'List<int> f(List<int> xs) => [for (final x in xs) if (x > 0) x];',
      'List<int> f(List<int> xs) => [for (final x in xs) if (x > 1) x];',
    );
    neverEqual(
      'typed rule needs a proven type: Stream-like unknown toList',
      CanonLevel.cl2,
      'f(s) => s.where((x) => x > 0).toList();',
      'f(s) => [for (final x in s) if (x > 0) x];',
    );
  });

  group('safety classes', () {
    test('Iterable emptiness is D, List is R', () {
      final d = canonOf(
        'bool f(Iterable<int> l) => l.length > 0;',
        CanonLevel.cl1,
      );
      expect(d.replaceable, isFalse);
      expect(d.firedNames, contains('empty_pred'));
      final r = canonOf('bool f(List<int> l) => l.length > 0;', CanonLevel.cl1);
      expect(r.replaceable, isTrue);
      expect(r.fired, isNot(0));
    });
    test('loop collect: impure body is D, pure is R', () {
      final impure = canonOf(
        'List<int> f(List<int> xs) { var r = <int>[]; for (final x in xs) { r.add(g(x)); } return r; }',
        CanonLevel.cl2,
      );
      expect(impure.firedNames, contains('collect_loop'));
      expect(impure.replaceable, isFalse);
      final pure = canonOf(
        'List<int> f(List<int> xs) { var r = <int>[]; for (final x in xs) { r.add(x + 1); } return r; }',
        CanonLevel.cl2,
      );
      expect(pure.firedNames, contains('collect_loop'));
      expect(pure.replaceable, isTrue);
    });
    test('List.from is detection only', () {
      expect(
        canonOf(
          'List<int> f(List<int> x) => List.from(x);',
          CanonLevel.cl1,
        ).replaceable,
        isFalse,
      );
    });
    test('D bits OR up: one D member makes the block non-replaceable', () {
      final r = canonOf(
        'bool f(Iterable<int> l, int a) { if (a > 1) return true; return l.length > 0 && !(!(a == 3)); }',
        CanonLevel.cl1,
      );
      expect(r.replaceable, isFalse);
      expect(r.dMask & r.fired, r.dMask);
    });
    test('rule table: unique ids, bits fit, named, levelled', () {
      final ids = <int>{};
      for (final r in canonRules) {
        expect(ids.add(r.id), isTrue, reason: r.name);
        expect(r.id, lessThan(60));
        expect(r.name, isNotEmpty);
        expect(r.level.n, inInclusiveRange(1, 2));
      }
      expect(canonRules.where((r) => r.typed).length, greaterThan(3));
      expect(deferredRules, isNotEmpty);
    });
    test('typed rules do not run without type facts (TypeMode.none)', () {
      final r = canonOf(
        'bool f(List<int> l) => l.length > 0;',
        CanonLevel.cl2,
        types: TypeMode.none,
      );
      expect(r.fired, 0);
    });
    test('CL3/CL4 are documented stubs behaving as CL2', () {
      expect(CanonLevel.cl3.isStub && CanonLevel.cl4.isStub, isTrue);
      const s =
          'bool f(List<int> xs) { for (final x in xs) { if (x > 3) return true; } return false; }';
      expect(hashAt(s, CanonLevel.cl3), hashAt(s, CanonLevel.cl2));
      expect(CanonLevel.cl2.cacheKey('A1'), 'CL2/A1');
    });
  });

  group('normalizeSource adapter', () {
    String stream(String src, CanonLevel l) => normalizeSource(
          src,
          options: NormalizeOptions(canon: l),
        ).tokens.map((t) => t.text).join(' ');
    test('equal streams for idiom variants at CL1, different at CL0', () {
      const a =
          'int f(int? n) { if (n != null) { return n; } else { return 0; } }';
      const b = 'int g(int? m) { return m ?? 0; }';
      expect(stream(a, CanonLevel.cl1), stream(b, CanonLevel.cl1));
      expect(stream(a, CanonLevel.cl0), isNot(stream(b, CanonLevel.cl0)));
    });
    test('statement spans and offsets stay valid', () {
      const src =
          'class A {\n  int f(List<int> xs) {\n    var r = <int>[];\n    for (final x in xs) { r.add(x); }\n    return r.length;\n  }\n}\nint g(int a) { return a; }\n';
      final u = normalizeSource(
        src,
        options: const NormalizeOptions(canon: CanonLevel.cl2),
      );
      for (final s in u.statements) {
        expect(s.start, lessThan(s.end));
        expect(s.end, lessThanOrEqualTo(u.tokens.length));
      }
      var last = -1;
      for (final t in u.tokens) {
        expect(t.offset, greaterThanOrEqualTo(last));
        last = t.offset;
      }
      expect(u.tokens.map((t) => t.text), contains(r'$fn'));
    });
    test('canon-only file without members is unchanged', () {
      const src = 'final x = 1 + 2;\n';
      expect(stream(src, CanonLevel.cl2), stream(src, CanonLevel.cl0));
    });
  });

  group('canon block normalizer', () {
    test('token offsets are non-decreasing and tokens carry fired bits', () {
      const src =
          'List<int> f(List<int> xs) { var r = <int>[]; for (final x in xs) { if (x > 0) r.add(x * 2); } return r; }';
      final fn = membersOf(src).first;
      final toks = blockNormalizerFor(CanonLevel.cl2).normalize(fn);
      var o = -1, e = -1;
      for (final t in toks) {
        expect(t.offset, greaterThanOrEqualTo(o));
        expect(t.end, greaterThanOrEqualTo(e));
        o = t.offset;
        e = t.end;
      }
      expect(toks.first.canonFired, isNot(0));
    });
  });
}
