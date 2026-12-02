import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/match/guards.dart';
import 'package:saropa_scan/src/match/token_matcher.dart' show applyTemplate;
import 'package:test/test.dart';

CatalogEntry rule(
  String id,
  String pattern,
  String replacement, {
  Map<String, dynamic> guards = const <String, dynamic>{},
  String receiverType = '',
}) =>
    CatalogEntry(
      id: id,
      util: 'u',
      import: '',
      pattern: pattern,
      replacement: replacement,
      matcher: 'tokens',
      confidence: 0.9,
      safety: 'safe',
      receiverType: receiverType,
      guards: guards,
    );

/// Applies every fix edit of [src]'s findings (single-line sources only).
String applyFixes(CatalogMatcher m, String src) {
  final edits = [for (final f in m.scanSource(src, 't.dart')) ...?f.fix?.edits]
    ..sort((a, b) => b.range.startCol.compareTo(a.range.startCol));
  var out = src;
  for (final e in edits) {
    out = out.replaceRange(e.range.startCol - 1, e.range.endCol - 1, e.newText);
  }
  return out;
}

List<String> texts(CatalogMatcher m, String src) => [
      for (final f in m.scanSource(src, 't.dart')) f.fix!.edits.single.newText,
    ];

void main() {
  group('defect 1: patterns starting with {', () {
    final m = CatalogMatcher([
      rule('merge', r'{...$1, ...$2}', r'$1.merge($2)'),
    ]);
    test('positive: map/set spread literal', () {
      expect(texts(m, 'var x = {...a, ...b};'), ['a.merge(b)']);
      expect(texts(m, 'Map f() => {...a.b, ...c()};'), ['a.b.merge(c())']);
    });
    test('negative: block and different literal', () {
      expect(texts(m, 'void f() { if (x) { g(a); } }'), isEmpty);
      expect(texts(m, 'var x = {...a};'), isEmpty);
      expect(texts(m, 'var x = [...a, ...b];'), isEmpty);
    });
    test('key/value template', () {
      final k = CatalogMatcher([rule('one', r'{$1: $2}', r'single($1, $2)')]);
      expect(texts(k, "var x = {'a': 1};"), ['single(\'a\', 1)']);
    });
  });

  group('defect 2: doubled parentheses', () {
    final m = CatalogMatcher([
      rule('none', r'$1.every(($2) => !($3))', r'$1.none(($2) => ($3))'),
    ]);
    test('positive: parenthesised capture is not re-wrapped', () {
      expect(
        applyFixes(m, 'var b = xs.every((e) => !(e > 1 && e < 5));'),
        'var b = xs.none((e) => (e > 1 && e < 5));',
      );
    });
    test('positive: simple capture gets its own parentheses', () {
      expect(
        applyFixes(m, 'var b = xs.every((e) => !e.isEven);'),
        'var b = xs.none((e) => (e.isEven));',
      );
    });
    test('negative: records keep their parentheses', () {
      expect(applyTemplate(r'f($1)', {'1': '(a, b)'}), 'f((a, b))');
      expect(applyTemplate(r'f($1)', {'1': '(a)(b)'}), 'f((a)(b))');
      expect(applyTemplate(r'f($1)', {'1': '(a + b)'}), 'f(a + b)');
    });
  });

  group('defect 3: top-level || precedence', () {
    final m = CatalogMatcher([
      rule('out', r'$1 < $2 || $1 > $3', r'$1.outside($2, $3)'),
    ]);
    test('positive', () {
      expect(texts(m, 'var b = x < 1 || x > 5;'), ['x.outside(1, 5)']);
      expect(texts(m, 'var b = p && (x < 1 || x > 5);'), ['x.outside(1, 5)']);
      expect(texts(m, 'var b = q || x < 1 || x > 5;'), ['x.outside(1, 5)']);
    });
    test('negative: after && or before &&', () {
      expect(texts(m, 'var b = p && x < 1 || x > 5;'), isEmpty);
      expect(texts(m, 'var b = x < 1 || x > 5 && p;'), isEmpty);
    });
  });

  group('defect 4: ?? {} span', () {
    final m = CatalogMatcher([rule('mo', r'$1 ?? {}', r'$1.orEmpty()')]);
    test('does not swallow the semicolon', () {
      expect(
        applyFixes(m, 'Map f(Map? c) { return c ?? {}; }'),
        'Map f(Map? c) { return c.orEmpty(); }',
      );
    });
    test('matches inside call arguments and parentheses', () {
      expect(
        applyFixes(m, 'var n = size(c ?? {});'),
        'var n = size(c.orEmpty());',
      );
      expect(
        applyFixes(m, 'var n = (c ?? {}).length;'),
        'var n = (c.orEmpty()).length;',
      );
    });
    test('negative: other defaults and tighter contexts', () {
      expect(texts(m, 'var n = c ?? [];'), isEmpty);
      expect(texts(m, 'var n = c ?? {1};'), isEmpty);
      expect(texts(m, 'var n = a + c ?? {};'), isEmpty);
    });
  });

  group('defect 5: guards', () {
    CatalogMatcher g(Map<String, dynamic> guards) => CatalogMatcher([
          rule('oe', r"$1 ?? ''", r'$1.orEmpty()', guards: guards),
        ]);
    test('noNullAwareInReceiver', () {
      final m = g({'noNullAwareInReceiver': true});
      expect(texts(m, "var x = a ?? '';"), ['a.orEmpty()']);
      expect(texts(m, "var x = a?.b ?? '';"), isEmpty);
      expect(texts(m, "var x = a?[0] ?? '';"), isEmpty);
      expect(texts(m, "var x = a.b ?? '';"), ['a.b.orEmpty()']);
    });
    test('receiverIsPlainIdentifier', () {
      final m = g({'receiverIsPlainIdentifier': true});
      expect(texts(m, "var x = a ?? '';"), ['a.orEmpty()']);
      expect(texts(m, "var x = a.b ?? '';"), isEmpty);
      expect(texts(m, "var x = f() ?? '';"), isEmpty);
    });
    test('holeIsSideEffectFree', () {
      final m = g({
        'holeIsSideEffectFree': [r'$1'],
      });
      expect(texts(m, "var x = a.b ?? '';"), ['a.b.orEmpty()']);
      expect(texts(m, "var x = next() ?? '';"), isEmpty);
      expect(texts(m, "var x = (i++) ?? '';").length, 0);
    });
    test('sameTextHoles', () {
      final m = CatalogMatcher([
        rule(
          'st',
          r'$1 > $2 ? $3 : $4',
          r'pick($1, $2)',
          guards: {
            'sameTextHoles': [r'$1', r'$3'],
          },
        ),
      ]);
      expect(texts(m, 'var x = a > b ? a : c;'), ['pick(a, b)']);
      expect(texts(m, 'var x = a > b ? z : c;'), isEmpty);
    });
    test('holeIsNotNullLiteral', () {
      final m = CatalogMatcher([
        rule(
          'nl',
          r'$1.isEmpty ? $2 : $1',
          r'$1.orDefault($2)',
          guards: {
            'holeIsNotNullLiteral': [r'$2'],
          },
        ),
      ]);
      expect(texts(m, 'var x = a.isEmpty ? b : a;'), ['a.orDefault(b)']);
      expect(texts(m, 'var x = a.isEmpty ? null : a;'), isEmpty);
      expect(
        guardsPass(
          {
            'holeIsNotNullLiteral': [r'$2'],
          },
          {'2': ' null '},
        ),
        isFalse,
      );
    });
    test('guardsPass unit + unknown keys ignored + JSON round trip', () {
      expect(guardsPass({'madeUp': 1}, {'1': 'a?.b'}), isTrue);
      final e = CatalogEntry.fromJson({
        'id': 'x',
        'pattern': r'$1 ?? 0',
        'matcher': 'tokens',
        'guards': {'noNullAwareInReceiver': true},
      });
      expect(e.guards['noNullAwareInReceiver'], true);
      expect(CatalogEntry.fromJson(e.toJson()).guards, e.guards);
      expect(CatalogEntry.fromJson({'id': 'y'}).guards, isEmpty);
      expect(
        CatalogEntry.fromJson({'id': 'y'}).toJson().containsKey('guards'),
        isFalse,
      );
    });
  });

  group('defect 6: receiver range', () {
    final m = CatalogMatcher([
      rule('oe', r"$1 ?? ''", r'$1.orEmpty()', receiverType: 'String?'),
    ]);
    test('records receiver offset/length of hole 1', () {
      const src = "var s = foo.bar ?? '';";
      final r = m.scanSourceDetailed(src, 't.dart').single;
      expect(
        src.substring(r.receiverOffset!, r.receiverOffset! + r.receiverLength!),
        'foo.bar',
      );
      expect(r.receiverRange!.startCol, 9);
      expect(r.receiverType, 'String?');
      expect(r.entry.id, 'oe');
    });
    test('scanSource and scanSourceDetailed agree', () {
      const src = "var s = a ?? ''; var t = b ?? '';";
      expect(
        m.scanSource(src, 't.dart').length,
        m.scanSourceDetailed(src, 't.dart').length,
      );
    });
    test('regex rule has no receiver', () {
      final rm = CatalogMatcher([
        const CatalogEntry(
          id: 'r',
          util: '',
          import: '',
          pattern: r'foo\(\)',
          matcher: 'regex',
        ),
      ]);
      final r = rm.scanSourceDetailed('var a = foo();', 't.dart').single;
      expect(r.receiverOffset, isNull);
    });
  });

  group('suppression shadows weaker overlapping rules', () {
    test('ignored outer rule does not surface inner rule', () {
      final m = CatalogMatcher([
        rule(
          'outer',
          r'$1.a == $2.a && $1.b == $2.b && $1.c == $2.c',
          r'$1.same($2)',
        ),
        rule('inner', r'$1.b == $2.b && $1.c == $2.c', r'$1.sameBC($2)'),
      ]);
      const src =
          'var s = x.a == y.a && x.b == y.b && x.c == y.c; // saropa_scan:ignore outer';
      expect(m.scanSource(src, 't.dart'), isEmpty);
      expect(
        m.scanSource(src.split(' //').first, 't.dart').single.ruleId,
        'outer',
      );
    });
  });
}
