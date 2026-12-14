// Adversarial matcher inputs: must never throw, must not match in strings or
// comments, must keep replacements syntactically valid.
import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late CatalogMatcher m;
  setUpAll(() async => m = await matcher());
  List<Finding> scan(String s) => m.scanSource(s, 'lib/t.dart');
  List<String> ids(String s) => scan(s).map((f) => f.ruleId).toList();

  group('degenerate files', () {
    test('empty / whitespace / BOM-only', () {
      for (final s in ['', ' ', '\n\n', '\uFEFF', '\r\n', '\t']) {
        expect(() => scan(s), returnsNormally, reason: 'input ${s.codeUnits}');
        expect(scan(s), isEmpty);
      }
    });

    test('syntax errors never throw; garbage yields no crash', () {
      final bad = [
        'void f( {',
        '}}}}}}',
        'class {',
        "String c(String s) => s[0].toUpperCase() + s.substring(1",
        "'unterminated string",
        "/* unterminated comment $hit",
        'int x = ;;; $hit;',
        '\u0000\u0001\u0002',
        'import ;',
        'void f() { if (a != null) b.add(a) }',
        '@@@ ### \$\$\$',
        '\u{1F600}' * 100,
      ];
      for (final s in bad) {
        expect(() => scan(s), returnsNormally, reason: s);
      }
    });

    test('valid hit survives a syntax error elsewhere in the file', () {
      final fs = scan('$hitFn\nvoid broken( {{{\n');
      expect(fs.map((f) => f.ruleId), contains('string.capitalize'));
    });

    test('lone surrogates in source', () {
      expect(() => scan('var s = "\uD800"; $hitFn'), returnsNormally);
    });

    test('huge single line (500k tokens) finishes and finds every hit', () {
      final sb = StringBuffer('void f(String s) {');
      for (var i = 0; i < 20000; i++) {
        sb.write('var a$i = $hit;');
      }
      sb.write('}');
      final sw = Stopwatch()..start();
      final fs = scan(sb.toString());
      expect(fs.length, 20000);
      expect(
        sw.elapsed.inSeconds,
        lessThan(30),
        reason: 'findings dedup is O(n^2): 10k hits 17s',
      );
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('50k-line file', () {
      final sb = StringBuffer();
      for (var i = 0; i < 50000; i++) {
        sb.writeln(
          i % 1000 == 0 ? 'String c$i(String s) => $hit;' : 'int v$i = $i;',
        );
      }
      final fs = scan(sb.toString());
      expect(fs.length, 50);
      expect(fs.last.range.startLine, 49001);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('deeply nested parens / lists / calls do not overflow the stack', () {
      for (final depth in [200, 2000]) {
        final nested = '${'(' * depth}1${')' * depth}';
        expect(
          () => scan('var x = $nested; $hitFn'),
          returnsNormally,
          reason: 'parens $depth',
        );
        final lists = '${'[' * depth}1${']' * depth}';
        expect(
          () => scan('var x = $lists; $hitFn'),
          returnsNormally,
          reason: 'lists $depth',
        );
        final calls = '${'f(' * depth}1${')' * depth}';
        expect(
          () => scan('var x = $calls; $hitFn'),
          returnsNormally,
          reason: 'calls $depth',
        );
      }
    });

    test('deep binary-expression chain (10k terms)', () {
      final e = List.filled(10000, 'a').join(' + ');
      expect(() => scan('var x = $e; $hitFn'), returnsNormally);
    });
  });

  group('line endings / BOM / unicode', () {
    test('LF, CRLF, CR and mixed give same findings (ignoring offsets)', () {
      const body = ['int a = 1;', hitFn, 'int b = 2;', hitFn];
      List<String> sig(
        String eol,
      ) =>
          scan(body.map((l) => l.replaceAll('\n', '')).join(eol) + eol)
              .map(
                (f) =>
                    '${f.ruleId}@${f.range.startLine}:${f.range.startCol}-${f.range.endLine}:${f.range.endCol}',
              )
              .toList();
      expect(sig('\r\n'), sig('\n'));
      final mixed =
          '${body[0]}\r\n${body[1].trim()}\n${body[2]}\r\n${body[3].trim()}\n';
      expect(scan(mixed).map((f) => f.range.startLine).toList(), [2, 4]);
    });

    test('CR-only (classic Mac) line endings report correct line numbers', () {
      final src = 'int a = 1;\r$hitFn'.replaceAll('\n', '\r');
      expect(scan(src).single.range.startLine, 2);
    });

    test('BOM char at start of string: hash equal to plain', () {
      final plain = scan('String c(String s) => $hit;').single;
      expect(scan('\uFEFFString c(String s) => $hit;').single.hash, plain.hash);
    });

    test('applying fix with CRLF + BOM yields valid, correct code', () {
      final src = '\uFEFFint a = 1;\r\nString c(String s) => $hit;\r\n';
      final out = applyFixes(src, scan(src));
      expect(out, contains('s.capitalize()'));
      expect(out, isNot(contains('toUpperCase')));
    });

    test('emoji / RTL / combining identifiers and strings', () {
      const src =
          "String مرحبا(String \u{1F600}s) => '\u{1F600}ש' + \u{1F600}s[0].toUpperCase() + \u{1F600}s.substring(1);\n"
          "String c(String s) => '\u202E\u{1F468}‍\u{1F469}' + $hit;\n"
          'String d(String s) => $hit;\n';
      final fs = scan(src);
      final last = fs.where((f) => f.range.startLine == 3);
      expect(last.length, 1);
      expect(last.single.range.startCol, 'String d(String s) => '.length + 1);
    });

    test(
        'columns after astral chars on same line are UTF-16 consistent with fix',
        () {
      final src = "var e = '\u{1F600}\u{1F600}'; String c(String s) => $hit;\n";
      final out = applyFixes(src, scan(src));
      expect(
        out,
        "var e = '\u{1F600}\u{1F600}'; String c(String s) => s.capitalize();\n",
      );
    });

    test('non-ASCII identifiers (invalid Dart) do not crash', () {
      const src =
          'String c(String \u00E9\u00E8) => \u00E9\u00E8[0].toUpperCase() + \u00E9\u00E8.substring(1);\n';
      expect(() => scan(src), returnsNormally);
    });
  });

  group('must NOT match in strings / comments', () {
    final snippets = <String, String>{
      'line comment': '// $hit\nvoid f(){}',
      'doc comment': '/// $hit\nvoid f(){}',
      'block comment': '/* $hit */ void f(){}',
      'nested block comment': '/* a /* $hit */ still comment */ void f(){}',
      'single-quoted string': "var s = '$hit';",
      'double-quoted string': 'var s = "$hit";',
      'triple string': "var s = '''\n$hit\n''';",
      'raw string': "var s = r'$hit';",
      'interpolated string text': "var s = 'prefix \${1} $hit';",
      'string with // inside': "var s = 'http://x'; // $hit",
    };
    snippets.forEach((name, src) {
      test(name, () => expect(ids(src), isNot(contains('string.capitalize'))));
    });

    test('regex rule inside a string literal (deprecated.nullPromotion)', () {
      expect(
        ids("var s = 'use x.isNullOrEmpty here';"),
        isEmpty,
        reason: 'regex rules ignore string literals',
      );
    });

    test('regex rule inside block comment', () {
      expect(ids('/* x.isNullOrEmpty */ void f(){}'), isEmpty);
      expect(ids('/*\n * x.isNullOrEmpty\n */ void f(){}'), isEmpty);
    });

    test('regex rule in doc comment with no space after //', () {
      expect(ids('//x.isNullOrEmpty\nvoid f(){}'), isEmpty);
    });

    test('regex rule: real code AFTER a string containing "// "', () {
      // `_inComment` treats any "// " earlier on the line as a comment start.
      expect(
        ids("var a = 'http:// x'; var b = c.isNullOrEmpty;"),
        contains('deprecated.nullPromotion'),
        reason:
            'real code after a string containing "// " must still be reported',
      );
    });

    test(
      'regex rule: leaked match inside multi-line block comment middle line',
      () {
        expect(ids('/*\nx.isNullOrEmpty\n*/ void f(){}'), isEmpty);
      },
    );

    test('regex rule: match inside string interpolation text', () {
      expect(ids("var s = '\${x.isNullOrEmpty}';"), isNotEmpty);
    });
  });

  group('precedence / replacement validity', () {
    test('await receiver (await a) ?? \'\'', () {
      const src =
          "Future<String> f(Future<String?> a) async => await a ?? '';\n";
      final out = applyFixes(src, scan(src));
      expect(
        out,
        anyOf(src, isNot(contains('await a.orEmpty()'))),
        reason: 'would change semantics',
      );
    });

    test('cast receiver: (x as String?) ?? \'\' without parens', () {
      const src = "String f(Object? x) => x as String? ?? '';\n";
      final out = applyFixes(src, scan(src));
      expect(parsesClean(out), isTrue, reason: out);
      expect(out, isNot(contains('as String?.orEmpty()')));
    });

    test('null-assert receiver a! ?? \'\'', () {
      const src = "String f(String? a) => a! ?? '';\n";
      final out = applyFixes(src, scan(src));
      expect(parsesClean(out), isTrue, reason: out);
    });

    test('ternary receiver: c ? a : b ?? \'\' keeps grouping', () {
      const src =
          "String f(bool c, String? a, String? b) => c ? a ?? '' : b ?? '';\n";
      final out = applyFixes(src, scan(src));
      expect(parsesClean(out), isTrue, reason: out);
      expect(
        out,
        "String f(bool c, String? a, String? b) => c ? a.orEmpty() : b.orEmpty();\n",
      );
    });

    test('a ?? b ?? \'\' chain', () {
      const src = "String f(String? a, String? b) => a ?? b ?? '';\n";
      final out = applyFixes(src, scan(src));
      expect(parsesClean(out), isTrue, reason: out);
      expect(
        out,
        anyOf("String f(String? a, String? b) => a ?? b.orEmpty();\n", src),
      );
    });

    test(
        'binary operand: x + a ?? \'\' (?? is lower than +) must not rewrite only part',
        () {
      const src = "String f(String x, String? a) => x + a ?? '';\n";
      final out = applyFixes(src, scan(src));
      expect(
        out,
        isNot(contains('x + a.orEmpty()')),
        reason: 'would change meaning',
      );
    });

    test('cascade receiver a..b ?? \'\'', () {
      const src = "Object f(List<int>? a) => (a?..add(1)) ?? [];\n";
      final out = applyFixes(src, scan(src));
      expect(parsesClean(out), isTrue, reason: out);
      expect(out, isNot(contains('..add(1).orEmpty')), reason: out);
    });

    test(
        'null-aware chain a?.b ?? \'\' becomes a?.b.orEmpty() (valid, may shift null-safety)',
        () {
      const src =
          "String f(A? a) => a?.name ?? '';\nclass A { String? name; }\n";
      final out = applyFixes(src, scan(src));
      expect(parsesClean(out), isTrue, reason: out);
    });

    test('!(a == null || a.isEmpty) style negations remain valid code', () {
      const src = "bool f(List<int>? a) => !(a == null || a.isEmpty);\n"
          "bool g(List<int> a) => !a.any((e) => e > 1) && !(a.every((e) => e > 1));\n";
      final out = applyFixes(src, scan(src));
      expect(parsesClean(out), isTrue, reason: out);
    });

    test('negated any inside larger boolean: x && !l.any(..) || y', () {
      const src =
          'bool f(bool x, bool y, List<int> l) => x && !l.any((e) => e > 1) || y;\n';
      final out = applyFixes(src, scan(src));
      expect(
        out,
        'bool f(bool x, bool y, List<int> l) => x && l.none((e) => e > 1) || y;\n',
      );
    });

    test('double negation !!l.any must not become !l.none', () {
      const src = 'bool f(List<int> l) => !!l.any((e) => e > 1);\n';
      final out = applyFixes(src, scan(src));
      expect(out, isNot(contains('!l.none')), reason: out);
    });

    test(
      'tighter operator before the match: 2 * (clamp ternary) / unary minus',
      () {
        for (final src in [
          'num f(num x) => -x < 0 ? 0 : x;\n',
          'num f(num x) => 5 - x < 0 ? 0 : x;\n',
          'num f(num y, num x) => y + x < 0 ? 0 : x;\n',
          'num f(num y, num x) => y > 0 ? y : x < 0 ? 0 : x;\n',
          'num f(num y, num x) => y > 0 && x < 0 ? 0 : x;\n',
        ]) {
          final out = applyFixes(src, scan(src));
          expect(parsesClean(out), isTrue, reason: out);
          // The only acceptable edits keep `y`/`5 -` etc. attached.
          expect(
            out,
            isNot(matches(RegExp(r'[-+&>] x\.clampNonNegative'))),
            reason: '$src => $out',
          );
        }
      },
    );

    test('postfix receivers: index, call, conditional in parens', () {
      for (final src in [
        "String f(List<String?> a) => a[0] ?? '';\n",
        "String f(String? Function() g) => g() ?? '';\n",
        "String f(bool c, String? a) => (c ? a : null) ?? '';\n",
      ]) {
        final out = applyFixes(src, scan(src));
        expect(parsesClean(out), isTrue, reason: '$src => $out');
        expect(out, isNot(contains('? a : null.orEmpty')), reason: out);
      }
    });

    test('redundantly parenthesised receiver keeps balanced parens', () {
      for (final src in [
        "String f(String? a) => (a) ?? '';\n",
        "String f(String s) => (s)[0].toUpperCase() + (s).substring(1);\n",
        'String f(String s) => s[0].toUpperCase() + (s.substring(1));\n',
        'String f(String s) => (s[0].toUpperCase()) + s.substring(1);\n',
        "num f(num x) => (x) < 0 ? 0 : (x);\n",
      ]) {
        final out = applyFixes(src, scan(src));
        expect(parsesClean(out), isTrue, reason: '$src => $out');
      }
    });

    test('ternary condition receiver: a ?? \'\' as conditional branch', () {
      const src = "String f(bool c, String? a) => c ? 'x' : a ?? '';\n";
      final out = applyFixes(src, scan(src));
      expect(out, "String f(bool c, String? a) => c ? 'x' : a.orEmpty();\n");
    });

    test('assignment operator ??= is not matched as ??', () {
      expect(ids("void f(String? a) { a ??= ''; }"), isEmpty);
    });

    test('same pattern nested inside itself', () {
      const src = "String f(String? a, String? b) => (a ?? '') + (b ?? '');\n"
          "String g(String s) => ($hit)[0].toUpperCase() + ($hit).substring(1);\n";
      final fs = scan(src);
      final out = applyFixes(src, fs);
      expect(parsesClean(out), isTrue, reason: out);
      // no overlapping fixes survived
      for (var i = 0; i < fs.length; i++) {
        for (var j = i + 1; j < fs.length; j++) {
          if (fs[i].fix != null && fs[j].fix != null) {
            expect(
              fs[i].range.overlaps(fs[j].range),
              isFalse,
              reason: '${fs[i].range} vs ${fs[j].range}',
            );
          }
        }
      }
    });

    test('capitalize applied to nested capitalize receiver', () {
      const src =
          'String g(String s) => (s[0].toUpperCase() + s.substring(1))[0].toUpperCase() + (s[0].toUpperCase() + s.substring(1)).substring(1);\n';
      final out = applyFixes(src, scan(src));
      expect(parsesClean(out), isTrue, reason: out);
    });

    test('multiple findings on one line all apply and stay valid', () {
      const src =
          "String f(String? a, String? b, String? c) => (a ?? '') + (b ?? '') + (c ?? '');\n";
      final fs = scan(src);
      expect(fs.length, 3);
      expect(
        applyFixes(src, fs),
        anyOf(
          "String f(String? a, String? b, String? c) => a.orEmpty() + b.orEmpty() + c.orEmpty();\n",
          "String f(String? a, String? b, String? c) => (a.orEmpty()) + (b.orEmpty()) + (c.orEmpty());\n",
        ),
      );
    });

    test('overlapping rule candidates never produce overlapping fixes', () {
      const src =
          'bool f(String a, String b) => a.toLowerCase().contains(b.toLowerCase()) && a.split(\' \').length > 1;\n';
      final fs = scan(src).where((f) => f.fix != null).toList();
      for (var i = 0; i < fs.length; i++) {
        for (var j = i + 1; j < fs.length; j++) {
          expect(fs[i].range.overlaps(fs[j].range), isFalse);
        }
      }
    });

    test(
        'receiver with side effects evaluated once: f() ?? \'\' and i++ in pattern repeated',
        () {
      // `$1.isEmpty ? null : $1` with $1 = f() is NOT equivalent to f().nullIfEmpty() when f has side effects.
      const src =
          'List<int>? f(List<int> Function() g) => g().isEmpty ? null : g();\n';
      final fs = scan(src);
      expect(
        fs.where(
          (f) => f.ruleId == 'list.nullIfEmpty' && f.fix?.safety == 'safe',
        ),
        isEmpty,
        reason:
            'receiver evaluated twice in the original; a safe auto-fix changes call count',
      );
    });

    test(
        'hole bound to identical text but different expression meaning (shadowing in lambda)',
        () {
      const src =
          'bool f(List<int> l, List<int> m) => l.any((e) => m.contains(e));\n';
      final out = applyFixes(src, scan(src));
      expect(parsesClean(out), isTrue, reason: out);
    });
  });

  group('safe-tier fixes must preserve semantics', () {
    test('weekend: p && sat || sun is not (p && isWeekend)', () {
      const src =
          'bool f(DateTime d, bool p) => p && d.weekday == DateTime.saturday || d.weekday == DateTime.sunday;\n';
      final out = applyFixes(src, scan(src));
      expect(out, isNot(contains('p && d.isWeekend')), reason: out);
    });

    test('weekend: sat || sun && p keeps `&& p` binding to sun only', () {
      const src =
          'bool f(DateTime d, bool p) => d.weekday == DateTime.saturday || d.weekday == DateTime.sunday && p;\n';
      final out = applyFixes(src, scan(src));
      expect(out, isNot(contains('d.isWeekend && p')), reason: out);
    });

    test(
        'side-effecting receiver duplicated in pattern is not auto-fixed as safe',
        () {
      for (final src in [
        'int? f(List<int> Function() g) => g().isNotEmpty ? g().last : null;\n',
        // (`g().toLowerCase().contains(...)` evaluates g() once in both forms, so it is not a repeated-hole case.)
      ]) {
        final fs = scan(src).where((f) => f.fix != null);
        expect(fs.where((f) => f.fix!.safety == 'safe'), isEmpty, reason: src);
      }
    });

    test(
        'ternary else-branch continuation: a.startsWith(b) ? a : b + a + c not rewritten',
        () {
      expect(
        ids(
          'String f(String a, String b, String c) => a.startsWith(b) ? a : b + a + c;\n',
        ),
        isEmpty,
      );
    });

    test('operands: p && year && month && day keeps the leading `p &&`', () {
      const src =
          'bool f(bool p, DateTime a, DateTime b) => p && a.year == b.year && a.month == b.month && a.day == b.day;\n';
      final out = applyFixes(src, scan(src));
      expect(parsesClean(out), isTrue, reason: out);
      expect(
        out,
        startsWith('bool f(bool p, DateTime a, DateTime b) => p && '),
      );
    });
  });

  group('modern Dart 3 syntax parses and does not crash', () {
    const modern = '''
sealed class Shape {}
final class Circle extends Shape { final double r; Circle(this.r); }
final class Sq extends Shape { final double s; Sq(this.s); }
extension type Meters(double v) implements double { Meters.zero() : v = 0; }
(int, String) rec() => (1, 'a');
({int x, int y}) named() => (x: 1, y: 2);
double area(Shape s) => switch (s) {
      Circle(r: final r) => 3.14 * r * r,
      Sq(:final s) => s * s,
    };
String d(Object o) {
  if (o case [int a, int b] when a > b) return 'pair';
  if (o case {'k': String v}) return v;
  var (a, b) = rec();
  final (:x, :y) = named();
  return switch (o) { int() || double() => 'num', String s => s, _ => '' };
}
enum E<T> with M { a<int>(1), b<int>(2); const E(this.v); final T v; }
mixin M {}
class const_ { const const_(); }
base class B {}
interface class I {}
mixin class MC {}
void f(String? q) { final s = q ?? ''; var l = [...?<int>[], if (s.isEmpty) 1, for (var i in [1]) i]; }
''';
    test('scan returns normally; hits inside modern code still found', () {
      final fs = scan('$modern\n$hitFn');
      expect(fs.map((f) => f.ruleId), contains('string.capitalize'));
      expect(fs.map((f) => f.ruleId), contains('string.orEmpty'));
    });

    test('patterns/switch guard text resembling a util is not matched', () {
      expect(
        ids(
          "String f(Object o) => switch (o) { String s when s.isEmpty => '', _ => '' };",
        ),
        isEmpty,
      );
    });

    test('part / part of / library directives and generated code', () {
      expect(() => scan("part of 'a.dart';\n$hitFn"), returnsNormally);
      expect(ids("part of 'a.dart';\n$hitFn"), contains('string.capitalize'));
      expect(
        () => scan(
          "part 'a.g.dart';\n// GENERATED CODE - DO NOT MODIFY BY HAND\n$hitFn",
        ),
        returnsNormally,
      );
      expect(
        () => scan('library;\nimport "dart:core" deferred as c;\n'),
        returnsNormally,
      );
    });

    test(
        'generated-code header file is still scanned (documented: should it be skipped?)',
        () {
      final fs = scan(
        '// GENERATED CODE - DO NOT MODIFY BY HAND\n// ignore_for_file: type=lint\n$hitFn',
      );
      expect(
        fs,
        isEmpty,
        reason: 'generated files should not receive auto-fix proposals',
      );
    });

    test('cascades', () {
      const src =
          'void f(List<int> o, int? v) { o..add(1)..add(2); if (v != null) o.add(v); }\n';
      expect(() => scan(src), returnsNormally);
      const src2 =
          'void f(List<int> o, int? v) { if (v != null) o..add(v)..add(2); }\n';
      final out = applyFixes(src2, scan(src2));
      expect(
        out,
        anyOf(src2, isNot(contains('addNotNull'))),
        reason: 'cascade drops second add',
      );
    });

    test('if-not-null add with else branch / extra statements is not rewritten',
        () {
      const src =
          'void f(List<int> o, int? v) { if (v != null) { o.add(v); print(v); } }\n';
      expect(ids(src), isNot(contains('list.addNotNull')));
      const src2 =
          'void f(List<int> o, int? v) { if (v != null) o.add(v); else o.clear(); }\n';
      final out = applyFixes(src2, scan(src2));
      expect(parsesClean(out), isTrue, reason: out);
      expect(out, isNot(contains('addNotNull(v); else')), reason: out);
    });

    test('macro-free: annotations / metadata / generics with >> tokens', () {
      const src =
          '@deprecated\nMap<String, List<Map<int, int>>> f(List<List<int>> a) => {};\n$hitFn';
      expect(ids(src), contains('string.capitalize'));
    });
  });

  group('suppression comment placement', () {
    String cap(String pre, [String post = '']) =>
        '$pre\nString c(String s) => $hit;$post\n';
    test('previous line, same line, rule list, wildcard', () {
      expect(scan(cap('// saropa_scan:ignore string.capitalize')), isEmpty);
      expect(
        scan(cap('', ' // saropa_scan:ignore string.capitalize')),
        isEmpty,
      );
      expect(
        scan(cap('// saropa_scan:ignore a.b, string.capitalize')),
        isEmpty,
      );
      expect(scan(cap('// saropa_scan:ignore')), isEmpty);
      expect(
        scan(cap('// saropa_scan:ignore-file string.capitalize')),
        isEmpty,
      );
    });
    test('standard ignore: / ignore_for_file: suppress scanner rule ids', () {
      expect(scan(cap('// ignore: string.capitalize')), isEmpty);
      expect(scan(cap('', ' // ignore: string.capitalize -- reason')), isEmpty);
      expect(scan(cap('// ignore: a_rule, string.capitalize')), isEmpty);
      expect(
        scan(cap('// ignore_for_file: string.capitalize -- reason')),
        isEmpty,
      );
    });
    test('standard ignore: of another rule or with no ids does not suppress',
        () {
      expect(scan(cap('// ignore: some_other_rule')), isNotEmpty);
      expect(scan(cap('// ignore:')), isNotEmpty);
      expect(scan(cap('// ignore: -- string.capitalize')), isNotEmpty);
      expect(scan(cap('// ignore: *')), isNotEmpty);
      expect(scan(cap('// ignore_for_file: *')), isNotEmpty);
      // Prose after the id list is not read as ids.
      expect(scan(cap('// ignore: other_rule string.capitalize')), isNotEmpty);
    });
    test('standard ignore: inside a string literal does not suppress', () {
      const src = "var t = '// ignore: string.capitalize';\n"
          'String c(String s) => $hit;\n';
      expect(scan(src), isNotEmpty);
    });
    test(
        'standard ignore: works on CRLF source and space-only ids stop at first',
        () {
      expect(scan(cap('// ignore: string.capitalize').replaceAll('\n', '\r\n')),
          isEmpty);
      expect(scan(cap('// ignore: other_rule string.capitalize')), isNotEmpty);
    });
    test('standard ignore: before the second line of a multi-line statement',
        () {
      const src = 'String c(String s) =>\n'
          '    // ignore: string.capitalize\n'
          '    $hit;\n';
      expect(scan(src), isEmpty);
    });
    test('trailing standard ignore: does not leak to the next line', () {
      const src = 'int z = 1; // ignore: string.capitalize\n'
          'String c(String s) => $hit;\n';
      expect(scan(src), isNotEmpty);
    });
    test('wrong rule id does not suppress', () {
      expect(scan(cap('// saropa_scan:ignore other.rule')), isNotEmpty);
    });
    test('two lines above does not suppress', () {
      expect(
        scan(
          '// saropa_scan:ignore string.capitalize\n\nString c(String s) => $hit;\n',
        ),
        isNotEmpty,
      );
    });
    test('rule id prefix must not suppress longer id', () {
      expect(scan(cap('// saropa_scan:ignore string.capital')), isNotEmpty);
    });
    test(
        '/* block */ style suppression is not supported (documented only // form)',
        () {
      expect(
        scan(cap('/* saropa_scan:ignore string.capitalize */')),
        isNotEmpty,
      );
    });
    test('CRLF files: suppression on previous line', () {
      expect(
        scan(
          cap('// saropa_scan:ignore string.capitalize')
              .replaceAll('\n', '\r\n'),
        ),
        isEmpty,
      );
    });
    test(
        'suppression on a multi-line match: comment above the SECOND line has no effect',
        () {
      const src =
          'String c(String s) =>\n    s[0].toUpperCase() +\n    // saropa_scan:ignore string.capitalize\n    s.substring(1);\n';
      expect(scan(src), isNotEmpty);
    });
    test('suppression text inside a string literal must not suppress', () {
      const src = "var t = '// saropa_scan:ignore string.capitalize ';\n$hitFn";
      expect(
        scan(src),
        isNotEmpty,
        reason:
            'ignore directive inside string literal suppressed a real finding',
      );
    });
    test('suppression in the middle of a doc comment block', () {
      expect(
        scan('/// text\n/// saropa_scan:ignore string.capitalize\n$hitFn'),
        isNotEmpty,
        reason:
            '/// without // directive is not a directive... but regex `//\\s*saropa_scan:ignore` matches `///`',
      );
    });
    test(
      'ignore-file with trailing text after rule uses "--" justification',
      () {
        expect(
          scan(
            '// saropa_scan:ignore-file string.capitalize -- legacy\n$hitFn',
          ),
          isEmpty,
        );
      },
    );
  });

  group('min-confidence / severity options', () {
    test(
        'minConfidence 1.1 filters everything; 0 filters nothing; NaN does not throw',
        () {
      expect(m.scanSource(hitFn, 'a.dart', minConfidence: 1.1), isEmpty);
      expect(m.scanSource(hitFn, 'a.dart', minConfidence: 0), isNotEmpty);
      expect(
        () => m.scanSource(hitFn, 'a.dart', minConfidence: double.nan),
        returnsNormally,
      );
    });
    test('severity off and ignoreRules', () {
      expect(
        m.scanSource(hitFn, 'a.dart', severities: {'string.capitalize': 'off'}),
        isEmpty,
      );
      expect(
        m.scanSource(hitFn, 'a.dart', ignoreRules: {'string.capitalize'}),
        isEmpty,
      );
    });
  });
}
