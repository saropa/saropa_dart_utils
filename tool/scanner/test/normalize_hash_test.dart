import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

String stream(String src) =>
    normalizeSource(src).tokens.map((t) => t.text).join(' ');

void main() {
  test('names, comments and spacing are ignored', () {
    final a = normalizeSource(
      'int f(int a, int b) { final c = a + b; return c; }',
    );
    final b = normalizeSource('''
      // hello
      num   g(num x,   num y) {
        var   z = x + y; /* block */
        return z;
      }''');
    expect(
      a.tokens.map((t) => t.text).toList(),
      b.tokens.map((t) => t.text).toList(),
    );
    expect(exactHash(a.tokens), exactHash(b.tokens));
  });

  test('locals renamed positionally by first use', () {
    expect(
      stream('int f(int a, int b) { return a + b; }'),
      contains(r'$0 + $1'),
    );
  });

  test('member names on non-local receivers are kept', () {
    final s = stream('void f(String a) { a.trim(); }');
    expect(s, contains('. trim'));
  });

  test('null != a is normalised to a != null', () {
    expect(
      stream('bool f(Object? a) => null != a;'),
      stream('bool f(Object? a) => a != null;'),
    );
  });

  test('trailing commas, this., redundant parens are dropped', () {
    expect(
      stream('class A { int x = 1; int f(int a,) => this.x + (a); }'),
      stream('class A { int x = 1; int f(int a) => x + a; }'),
    );
  });

  test('exact hash separates literals, struct hash does not', () {
    final a = normalizeSource('String f() => "abc" + "z";');
    final b = normalizeSource('String f() => "xyz" + "z";');
    final c = normalizeSource('int f() => 5000;');
    final d = normalizeSource('int f() => 6000;');
    expect(exactHash(a.tokens), exactHash(b.tokens)); // both STR
    expect(structHash(c.tokens), structHash(d.tokens));
    final e = normalizeSource('int f() => 0;');
    final g = normalizeSource('int f() => 1;');
    expect(
      exactHash(e.tokens),
      isNot(exactHash(g.tokens)),
    ); // significant literals
    expect(structHash(e.tokens), structHash(g.tokens));
  });

  test('statement spans are produced', () {
    final u = normalizeSource('void f() { var a = 1; var b = 2; }');
    expect(u.statements.length, 2);
    expect(u.textOf(u.statements[0].start, u.statements[0].end), 'a = 1;');
  });

  test('winnowing finds shared k-grams between near-miss code', () {
    String body(String extra) =>
        'int f(int a){ ${List.generate(20, (i) => 'a = a + $i * 2;').join()} $extra return a; }';
    final x = normalizeSource(body('a = a - 1;'));
    final y = normalizeSource(body('a = a - 7;'));
    final z = normalizeSource(
      'String g(String s){ return s.trim().toUpperCase(); }',
    );
    final fx = winnow(x.tokens);
    expect(fx, isNotEmpty);
    expect(winnowSimilarity(fx, winnow(y.tokens)), greaterThan(0.8));
    expect(winnowSimilarity(fx, winnow(z.tokens)), lessThan(0.2));
  });

  test('syntax errors do not throw', () {
    final u = normalizeSource('void f( { ');
    expect(u.hasErrors, isTrue);
  });
}
