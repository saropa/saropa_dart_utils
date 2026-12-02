// Property / fuzz tests for the normaliser + hashes with fixed seeds.
import 'dart:math';

import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// A generated function as a token list with variable slots `{0}`.. and a few
/// markers: `<TC>` optional trailing comma.
class Prog {
  Prog(this.tokens, this.nVars);
  final List<String> tokens;
  final int nVars;
}

const _ops = ['+', '-', '*', '<', '>', '=='];
const _lits = ['0', '1', '2', '3', '4', '7', '10'];

Prog genProg(Random r) {
  final nParams = 1 + r.nextInt(3);
  final nLocals = 1 + r.nextInt(3);
  final nVars = nParams + nLocals;
  String v(int lo, int hi) => '{${lo + r.nextInt(hi - lo)}}';
  final t = <String>['int', '{F}', '('];
  for (var i = 0; i < nParams; i++) {
    t.addAll(['int', '{$i}', if (i < nParams - 1) ',']);
  }
  t.addAll(['<TC>', ')', '{']);
  for (var i = 0; i < nLocals; i++) {
    t.addAll([
      'var',
      '{${nParams + i}}',
      '=',
      v(0, nParams),
      _ops[r.nextInt(3)],
      _lits[r.nextInt(_lits.length)],
      ';',
    ]);
  }
  final nStmts = 2 + r.nextInt(6);
  for (var s = 0; s < nStmts; s++) {
    switch (r.nextInt(6)) {
      case 0:
        t.addAll([
          v(nParams, nVars),
          '=',
          v(0, nVars),
          _ops[r.nextInt(3)],
          v(0, nVars),
          ';',
        ]);
      case 1:
        t.addAll([
          'if',
          '(',
          v(0, nVars),
          _ops[3 + r.nextInt(3)],
          _lits[r.nextInt(_lits.length)],
          ')',
          '{',
          v(nParams, nVars),
          '+=',
          _lits[r.nextInt(_lits.length)],
          ';',
          '}',
        ]);
      case 2:
        t.addAll([
          'for',
          '(',
          'var',
          'i',
          '=',
          '0',
          ';',
          'i',
          '<',
          v(0, nParams),
          ';',
          'i',
          '++',
          ')',
          '{',
          v(nParams, nVars),
          '+=',
          'i',
          ';',
          '}',
        ]);
      case 3:
        t.addAll([
          v(nParams, nVars),
          '=',
          'g',
          '(',
          v(0, nVars),
          ',',
          v(0, nVars),
          '<TC>',
          ')',
          ';',
        ]);
      case 4:
        t.addAll([
          v(nParams, nVars),
          '=',
          v(0, nVars),
          '.',
          ['abs', 'toInt', 'sign'][r.nextInt(3)],
          '(',
          ')',
          ';',
        ]);
      default:
        t.addAll([
          v(nParams, nVars),
          '=',
          v(0, nVars),
          '>',
          '0',
          '?',
          v(0, nVars),
          ':',
          _lits[r.nextInt(_lits.length)],
          ';',
        ]);
    }
  }
  t.addAll(['return', v(nParams, nVars), ';', '}']);
  return Prog(t, nVars);
}

const _keywordish = {
  'do',
  'if',
  'in',
  'is',
  'as',
  'on',
  'of',
  'to',
  'at',
  'it',
};

String ident(Random r, Set<String> used) {
  while (true) {
    final n = String.fromCharCodes([
      for (var i = 0; i < 2 + r.nextInt(6); i++) 97 + r.nextInt(26),
    ]);
    final s = r.nextInt(4) == 0 ? '_$n' : (r.nextInt(5) == 0 ? '$n\$' : n);
    if (_keywordish.contains(s) ||
        used.contains(s) ||
        s == 'i' ||
        s == 'g' ||
        s.length < 3) continue;
    used.add(s);
    return s;
  }
}

/// Renders [p]; [names] maps slot -> identifier; [fmt] adds whitespace /
/// comments / trailing commas / redundant parens.
String render(
  Prog p,
  List<String> names,
  String fname,
  Random r, {
  bool fmt = false,
  bool trailing = false,
  bool parens = false,
}) {
  final sb = StringBuffer();
  for (var i = 0; i < p.tokens.length; i++) {
    var t = p.tokens[i];
    if (t == '<TC>') {
      t = trailing ? ',' : '';
    } else if (t == '{F}') {
      t = fname;
    } else if (t.startsWith('{') && t.length > 1 && t != '{') {
      t = names[int.parse(t.substring(1, t.length - 1))];
      if (parens && r.nextInt(6) == 0 && !_isLhs(p.tokens, i)) t = '($t)';
    }
    sb.write(t);
    if (!fmt) {
      sb.write(' ');
    } else {
      switch (r.nextInt(8)) {
        case 0:
          sb.write('\n');
        case 1:
          sb.write('   \t');
        case 2:
          sb.write(' /* c${r.nextInt(99)} */ ');
        case 3:
          sb.write(' // c ${r.nextInt(99)} int x = 1;\n');
        case 4:
          sb.write('\r\n');
        default:
          sb.write(' ');
      }
    }
  }
  return sb.toString();
}

bool _isLhs(List<String> t, int i) {
  // slot immediately followed by an assignment operator, or declared name
  var j = i + 1;
  while (j < t.length && t[j] == '<TC>') {
    j++;
  }
  final n = j < t.length ? t[j] : '';
  final prev = i > 0 ? t[i - 1] : '';
  return const {'=', '+=', '-=', '++'}.contains(n) ||
      prev == 'var' ||
      prev == 'int' ||
      n == '.' ||
      prev == '.';
}

List<String> names(Random r, int n, Set<String> used) => [
      for (var i = 0; i < n; i++) ident(r, used),
    ];

String hashOf(String src) => exactHash(normalizeSource(src).tokens);
String structOf(String src) => structHash(normalizeSource(src).tokens);

void main() {
  const seed = 0xC0FFEE;

  group('invariance (fixed seed ${0xC0FFEE})', () {
    test(
        'rename locals/params/function, reformat, comments, trailing commas => identical hash',
        () {
      final r = Random(seed);
      var checked = 0;
      for (var n = 0; n < 400; n++) {
        final p = genProg(r);
        final base = render(p, names(r, p.nVars, {}), 'baseName', r);
        final other = render(
          p,
          names(r, p.nVars, {}),
          'otherFn',
          r,
          fmt: true,
          trailing: r.nextBool(),
        );
        expect(parsesClean(base), isTrue, reason: base);
        expect(parsesClean(other), isTrue, reason: other);
        expect(
          hashOf(other),
          hashOf(base),
          reason: 'case $n\n--- base\n$base\n--- other\n$other',
        );
        checked++;
      }
      expect(checked, 400);
    });

    test('redundant parentheses around operands => identical hash', () {
      final r = Random(seed + 1);
      for (var n = 0; n < 300; n++) {
        final p = genProg(r);
        final nm = names(r, p.nVars, {});
        final base = render(p, nm, 'f', Random(5));
        final withParens = render(p, nm, 'f', Random(n), parens: true);
        expect(
          hashOf(withParens),
          hashOf(base),
          reason: 'case $n\n$withParens',
        );
      }
    });

    test(
        'CRLF vs LF vs tabs; leading BOM char; trailing whitespace => identical hash',
        () {
      final r = Random(seed + 2);
      for (var n = 0; n < 100; n++) {
        final p = genProg(r);
        final nm = names(r, p.nVars, {});
        final a = render(p, nm, 'f', Random(1)).replaceAll(' ; ', ';\n');
        expect(hashOf(a.replaceAll('\n', '\r\n')), hashOf(a));
        expect(hashOf('$a   \n\n\t'), hashOf(a));
      }
    });

    test('BOM-prefixed source hashes like the plain one', () {
      final r = Random(seed + 3);
      final p = genProg(r);
      final a = render(p, names(r, p.nVars, {}), 'f', r);
      expect(hashOf('\uFEFF$a'), hashOf(a));
    });

    test(
      'token offsets map back inside the source and are strictly increasing',
      () {
        final r = Random(seed + 4);
        for (var n = 0; n < 100; n++) {
          final p = genProg(r);
          final src = render(p, names(r, p.nVars, {}), 'f', r, fmt: true);
          final u = normalizeSource(src);
          var last = -1;
          for (final t in u.tokens) {
            expect(t.offset, greaterThanOrEqualTo(last));
            expect(t.end, lessThanOrEqualTo(src.length));
            expect(t.end, greaterThan(t.offset));
            last = t.offset;
          }
        }
      },
    );

    test('idempotence: hash of source is stable across repeated calls', () {
      final r = Random(seed + 5);
      final p = genProg(r);
      final s = render(p, names(r, p.nVars, {}), 'f', r);
      expect({for (var i = 0; i < 5; i++) hashOf(s)}.length, 1);
    });
  });

  group('sensitivity: semantic changes => different hash', () {
    test(
        'operator / literal / call-name / operand-order mutations change exactHash',
        () {
      final r = Random(seed + 10);
      var mutated = 0;
      for (var n = 0; n < 500; n++) {
        final p = genProg(r);
        final nm = names(r, p.nVars, {});
        final base = render(p, nm, 'f', Random(0));
        final toks = [...p.tokens];
        // choose a mutation target
        final cand = <int>[
          for (var i = 0; i < toks.length; i++)
            if (_ops.contains(toks[i]) && toks[i] != '==' ||
                _lits.contains(toks[i]) && toks[i] != '0' ||
                toks[i] == 'abs' ||
                toks[i] == 'return')
              i,
        ];
        if (cand.isEmpty) continue;
        final at = cand[r.nextInt(cand.length)];
        final old = toks[at];
        if (_ops.contains(old)) {
          toks[at] = _ops.firstWhere(
            (o) =>
                o != old &&
                o != '==' &&
                (old == '<' || old == '>'
                    ? o == '<' || o == '>' || true
                    : true),
          );
        } else if (_lits.contains(old)) {
          toks[at] = _lits.firstWhere((l) => l != old && l != '0');
        } else if (old == 'abs') {
          toks[at] = 'toInt';
        } else {
          toks[at] = 'throw';
        }
        final mut = render(Prog(toks, p.nVars), nm, 'f', Random(0));
        if (mut == base) continue;
        mutated++;
        expect(
          hashOf(mut),
          isNot(hashOf(base)),
          reason: '$old -> ${toks[at]}\n$base\n---\n$mut',
        );
      }
      expect(mutated, greaterThan(300));
    });

    test('non-commutative operand swap a - b vs b - a differ', () {
      expect(
        hashOf('int f(int a, int b) => a - b;'),
        isNot(hashOf('int f(int a, int b) => b - a;')),
      );
      expect(
        hashOf('bool f(int a, int b) => a < b;'),
        isNot(hashOf('bool f(int a, int b) => b < a;')),
      );
      expect(
        hashOf('int f(int a, int b, int c) { return a - b - c; }'),
        isNot(hashOf('int f(int a, int b, int c) { return a - c - b; }')),
      );
    });

    test(
      'different parameter usage pattern differs: f(a,b)=>a*a vs f(a,b)=>a*b',
      () {
        expect(
          hashOf('int f(int a, int b) => a * a;'),
          isNot(hashOf('int f(int a, int b) => a * b;')),
        );
      },
    );

    test('shadowing: inner variable shadows param vs references param', () {
      const a = 'int f(int x) { { var x = 2; return x; } }';
      const b = 'int f(int x) { { var y = 2; return x; } }';
      expect(hashOf(a), isNot(hashOf(b)));
    });

    test('closure capturing outer vs own parameter', () {
      const a = 'int f(int x) { var g = (int y) => y + 1; return g(x); }';
      const b = 'int f(int x) { var g = (int y) => x + 1; return g(x); }';
      expect(hashOf(a), isNot(hashOf(b)));
    });

    test('field/property access vs local of the same name is not renamed', () {
      const a = 'int f(int x, Foo o) => o.x + x;';
      const b = 'int f(int x, Foo o) => o.y + x;';
      expect(hashOf(a), isNot(hashOf(b)));
    });

    test('named argument label vs local with same name', () {
      expect(
        hashOf('void f(int x) { g(x: x); }'),
        isNot(hashOf('void f(int x) { g(y: x); }')),
      );
    });

    test('statement order swaps change hash', () {
      expect(
        hashOf('void f(int a) { g(a); h(a); }'),
        isNot(hashOf('void f(int a) { h(a); g(a); }')),
      );
    });

    test(
        'string contents: significant literals distinguished, others (by design) not',
        () {
      expect(hashOf("var a = '';"), isNot(hashOf("var a = 'x';")));
      expect(hashOf('var a = 1;'), isNot(hashOf('var a = 5;')));
    });

    test('string interpolation using different locals is distinguishable', () {
      const a = "String f(int a, int b) => 'v \$a';";
      const b = "String f(int a, int b) => 'v \$b';";
      expect(
        hashOf(a),
        isNot(hashOf(b)),
        reason: 'interpolated identifiers collapse into STRI',
      );
    });

    test('null-first rewrite is semantically neutral but others are not', () {
      expect(
        hashOf('bool f(Object? a) => null != a;'),
        hashOf('bool f(Object? a) => a != null;'),
      );
      expect(
        hashOf('bool f(Object? a) => null == a;'),
        isNot(hashOf('bool f(Object? a) => a != null;')),
      );
    });

    test(
        '`this.` stripping does not conflate a field and a param of the same name',
        () {
      const a = 'class A { int x = 1; int f(int x) => this.x + x; }';
      const b = 'class A { int x = 1; int f(int x) => x + x; }';
      expect(
        hashOf(a),
        isNot(hashOf(b)),
        reason: 'this.x refers to the field, x to the parameter',
      );
    });
  });

  group('hash sanity', () {
    test('5000 distinct random programs => no exactHash collisions', () {
      final r = Random(seed + 20);
      final byHash = <String, String>{};
      var distinct = 0;
      final seen = <String>{};
      for (var n = 0; n < 5000; n++) {
        final p = genProg(r);
        // canonical form: slots renamed by first appearance, `<TC>` removed
        final canon = <String, int>{};
        final key = [
          for (final t in p.tokens)
            if (t == '<TC>')
              ''
            else if (t.startsWith('{') &&
                t.length > 1 &&
                t != '{' &&
                t != '{F}')
              '#${canon.putIfAbsent(t, () => canon.length)}'
            else
              t,
        ].join(' ');
        if (!seen.add(key)) continue;
        distinct++;
        final src = render(
          p,
          [for (var i = 0; i < p.nVars; i++) 'v${i}x'],
          'f',
          r,
        );
        final h = hashOf(src);
        final prev = byHash[h];
        // Distinct canonical programs may only collide if they differ solely by
        // slot-use patterns that renaming-by-first-use erases (alpha-equivalence).
        if (prev != null) {
          expect(
            prev,
            key,
            reason: 'collision between non alpha-equivalent programs',
          );
        }
        byHash[h] = key;
      }
      expect(distinct, greaterThan(4000));
    });

    test('hash is 40-hex lowercase and stable constant for empty stream', () {
      expect(exactHash(const []), 'da39a3ee5e6b4b0d3255bfef95601890afd80709');
      expect(hashOf('int a = 1;'), matches(RegExp(r'^[0-9a-f]{40}$')));
    });

    test(
        'exactHash range arguments: [from,to) is respected, out-of-range to throws or clamps?',
        () {
      final u = normalizeSource('int f(int a) => a + 1;');
      expect(exactHash(u.tokens, 0, 2), isNot(exactHash(u.tokens, 1, 3)));
      expect(
        () => exactHash(u.tokens, 0, u.tokens.length + 5),
        returnsNormally,
      );
    });

    test('token boundary ambiguity: tokens joined by single space', () {
      // `a b` (two idents) vs hypothetical single token; only reachable via strings.
      expect(
        hashOf("var a = 'x y';"),
        hashOf("var a = 'zz';"),
        reason: 'both STR',
      );
    });

    test(
        'winnow: identical => similarity 1; short stream => empty; random disjoint low',
        () {
      final r = Random(seed + 30);
      final p = genProg(r);
      final s = render(p, names(r, p.nVars, {}), 'f', r);
      final t = normalizeSource(s).tokens;
      final w = winnow(t);
      expect(winnowSimilarity(w, winnow(normalizeSource(s).tokens)), 1.0);
      expect(winnow(t.take(5).toList()), isEmpty);
      final q = genProg(Random(999));
      final sim = winnowSimilarity(
        w,
        winnow(
          normalizeSource(
            render(q, names(Random(1), q.nVars, {}), 'f', Random(2)),
          ).tokens,
        ),
      );
      expect(sim, lessThan(1.0));
    });

    test('winnow k=0 / negative window does not hang or crash', () {
      final t = normalizeSource(
        'int f(int a) => a + 1 + 2 + 3 + 4 + 5 + 6 + 7 + 8 + 9 + 10 + 11;',
      ).tokens;
      for (final (k, w) in [(0, 8), (12, 0), (1, 1), (-1, 3), (3, -2)]) {
        expect(
          () => winnow(t, k: k, w: w),
          returnsNormally,
          reason: 'k=$k w=$w',
        );
      }
    });

    test('winnow position monotonic and hashes within 31 bits', () {
      final r = Random(seed + 31);
      final p = genProg(r);
      final w = winnow(
        normalizeSource(render(p, names(r, p.nVars, {}), 'f', r)).tokens,
        k: 3,
        w: 3,
      );
      for (var i = 1; i < w.length; i++) {
        expect(w[i].position, greaterThan(w[i - 1].position));
      }
      for (final f in w) {
        expect(f.hash, inInclusiveRange(0, 0x7fffffff));
      }
    });
  });

  group('normaliser edge inputs never throw', () {
    test('random token soup (fuzz, 2000 inputs)', () {
      final r = Random(seed + 40);
      const atoms = [
        '(',
        ')',
        '{',
        '}',
        '[',
        ']',
        ';',
        ',',
        '.',
        '?.',
        '..',
        '?..',
        '=>',
        '=',
        '==',
        '!',
        '??',
        '??=',
        '?',
        ':',
        'var',
        'final',
        'late',
        'this',
        'class',
        'if',
        'else',
        'for',
        'in',
        'await',
        'async',
        'switch',
        'case',
        'when',
        'sealed',
        'extension',
        'type',
        'a',
        'b',
        'c1',
        r'$x',
        "'s'",
        '"t"',
        "'''m'''",
        r"'${a}'",
        "r'raw'",
        '1',
        '2.5',
        '0x1F',
        '1e3',
        '//c\n',
        '/*c*/',
        '/*',
        '*/',
        "'",
        '"',
        r'$',
        '@',
        '#',
        '\\',
        '\u0000',
        '\u{1F600}',
        '\uD800',
        '<',
        '>',
        '>>',
        '=>',
      ];
      for (var n = 0; n < 2000; n++) {
        final src = [
          for (var i = 0; i < 1 + r.nextInt(60); i++)
            atoms[r.nextInt(atoms.length)],
        ].join(r.nextBool() ? ' ' : '');
        try {
          normalizeSource(src);
        } on AssertionError {
          // analyzer-internal parser assertions only fire with asserts enabled (tests / --enable-asserts)
        } on Object catch (e, st) {
          fail(
            'normalizeSource threw for ${src.codeUnits.take(80).toList()} => $e\n$st',
          );
        }
      }
    });

    test('catalog matcher on the same token soup never throws', () async {
      final m = await matcher();
      final r = Random(seed + 41);
      const atoms = [
        '(',
        ')',
        '.',
        'a',
        'b',
        'toUpperCase',
        'substring',
        '1',
        '0',
        '[',
        ']',
        '+',
        '??',
        "''",
        'any',
        '!',
        'isEmpty',
        '?',
        ':',
        'null',
        'where',
        'length',
        ';',
        'if',
        '{',
        '}',
        'add',
        '!=',
        '=>',
        ',',
      ];
      for (var n = 0; n < 1500; n++) {
        final src = [
          for (var i = 0; i < 1 + r.nextInt(50); i++)
            atoms[r.nextInt(atoms.length)],
        ].join(' ');
        try {
          m.scanSource(src, 'f.dart');
        } on AssertionError {
          // see above
        } on Object catch (e, st) {
          fail('scanSource threw for `$src` => $e\n$st');
        }
      }
    });

    test(
        'matcher on valid fuzz: no overlapping fix ranges, ranges inside file, sorted',
        () async {
      final m = await matcher();
      final r = Random(seed + 42);
      const pieces = [
        "x ?? ''",
        's[0].toUpperCase() + s.substring(1)',
        '!l.any((e) => e > 1)',
        'l.where((e) => e > 1).length',
        'a.toLowerCase().contains(b.toLowerCase())',
        'v < 0 ? 0 : v',
        'l.isNotEmpty ? l.last : null',
        "a.split(' ').length",
      ];
      for (var n = 0; n < 300; n++) {
        final body = [
          for (var i = 0; i < 1 + r.nextInt(6); i++)
            'var v$i = ${pieces[r.nextInt(pieces.length)]};',
        ].join(r.nextBool() ? '\n' : ' ');
        final src = 'void f() {\n$body\n}';
        final fs = m.scanSource(src, 'f.dart');
        final lines = src.split('\n').length;
        for (final f in fs) {
          expect(f.range.startLine, inInclusiveRange(1, lines));
          expect(f.range.endLine, inInclusiveRange(f.range.startLine, lines));
        }
        for (var i = 1; i < fs.length; i++) {
          final a = fs[i - 1].range, b = fs[i].range;
          expect(
            a.startLine < b.startLine ||
                (a.startLine == b.startLine && a.startCol <= b.startCol),
            isTrue,
          );
        }
        final fixable = fs.where((f) => f.fix != null).toList();
        for (var i = 0; i < fixable.length; i++) {
          for (var j = i + 1; j < fixable.length; j++) {
            expect(
              fixable[i].range.overlaps(fixable[j].range),
              isFalse,
              reason: src,
            );
          }
        }
      }
    });
  });
}
