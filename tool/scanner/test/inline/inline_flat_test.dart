import 'dart:io';

import 'package:saropa_scan/src/inline/inline.dart';
import 'package:test/test.dart';

FnIndex _snippet(String src) {
  final ix = FnIndex('snip')..addSource('snip.dart', src);
  ix.finish();
  return ix;
}

/// Level-0 exact hash of the first function of a snippet.
String _flatHash(String src) {
  final ix = _snippet(src);
  final f = ix.fns.firstWhere((f) => !f.isPrivate || true);
  return levelHashes(Expander(ix), f).first.exact;
}

Set<String> _hashes(Expander ex, FnDef f) => levelHashes(ex, f).map((h) => h.exact).toSet();

void main() {
  group('synthetic inlining equals hand-flattened code', () {
    test('expression helper, pure args (case 1: library composite)', () {
      final ix = _snippet('''
bool _isBlank(String s) => s.trim().isEmpty;
bool hasContent(String text) => !_isBlank(text);
''');
      final f = ix.byName['hasContent']!.single;
      final flat = _flatHash('bool hasContent(String x) => !x.trim().isEmpty;');
      expect(_hashes(Expander(ix), f), contains(flat));
    });

    test('multi-statement helper at return position', () {
      final ix = _snippet('''
String _clean(String s) {
  final t = s.trim();
  return t.toLowerCase();
}
String slug(String name) {
  return _clean(name);
}
''');
      final f = ix.byName['slug']!.single;
      final flat = _flatHash('String slug(String name) { final q = name.trim(); return q.toLowerCase(); }');
      expect(_hashes(Expander(ix), f), contains(flat));
    });

    test('local-variable hygiene: callee local named like caller local', () {
      final ix = _snippet('''
int _twice(int n) {
  final t = n * 2;
  return t + 1;
}
int run(int t) {
  final r = _twice(t);
  return r + t;
}
''');
      final f = ix.byName['run']!.single;
      final flat = _flatHash('''
int run(int t) {
  final q = t * 2;
  final r = q + 1;
  return r + t;
}''');
      expect(_hashes(Expander(ix), f), contains(flat));
    });

    test('impure argument bound to a temp, evaluated once, in order', () {
      final ix = _snippet('''
int _sq(int n) { final m = n; return m * m; }
int go(int Function() next) {
  final v = _sq(next());
  return v;
}
''');
      final f = ix.byName['go']!.single;
      final e = Expander(ix).expand(f, 1);
      expect(e.inlined, hasLength(1));
      expect(e.text, contains('final _i0_n = next();'));
      // Without a temp `next()` would be called twice.
      expect(RegExp(r'next\(\)').allMatches(e.text), hasLength(1));
    });

    test('recursion is cut at the cycle, never expanded', () {
      final ix = _snippet('''
int fact(int n) => n <= 1 ? 1 : n * fact(n - 1);
int ping(int n) => n == 0 ? 0 : pong(n - 1);
int pong(int n) => n == 0 ? 1 : ping(n - 1);
int top(int n) => fact(n) + ping(n);
''');
      expect(ix.recursive, containsAll(<String>[for (final f in ix.fns.where((f) => f.name != 'top')) f.id]));
      final e = Expander(ix, maxDepth: 3).expand(ix.byName['top']!.single, 3);
      expect(e.inlined, isEmpty);
      expect(e.refused.join(), contains('recursion'));
    });

    test('budget stops expansion', () {
      final ix = _snippet('''
int _big(int a) { final b = a + 1; final c = b * 2; final d = c - 3; return d + a * b * c; }
int top(int a) => _big(a);
''');
      final e = Expander(ix, budgetTokens: 10).expand(ix.byName['top']!.single, 1);
      expect(e.budgetHit, isTrue);
      expect(e.inlined, isEmpty);
    });

    test('depth: depth 2 reaches a helper of a helper, depth 1 does not', () {
      final ix = _snippet('''
int _c(int x) => x + 100;
int _b(int x) => _c(x) * 2;
int a(int x) => _b(x) - 1;
''');
      final f = ix.byName['a']!.single;
      final ex = Expander(ix);
      expect(ex.expand(f, 1).text, contains('_c('));
      expect(ex.expand(f, 2).text, isNot(contains('_c(')));
      final flat = _flatHash('int a(int x) => (x + 100) * 2 - 1;');
      expect(_hashes(ex, f), contains(flat));
    });
  });

  final libDir = Directory('../../lib');
  group('real library composites equal hand-flattened versions', () {
    late FnIndex lib;
    late Expander ex;
    setUpAll(() {
      lib = FnIndex('lib');
      for (final f in libDir.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        lib.addSource(f.path, f.readAsStringSync());
      }
      lib.finish();
      ex = Expander(lib);
    });
    FnDef get(String owner, String name) =>
        lib.byName[name]!.firstWhere((f) => (f.owner ?? '') == owner, orElse: () => throw StateError('$owner.$name'));

    final cases = <(String, String, String)>[
      // (owner, name, flat version)
      ('', 'mapRange', '''
double mapRange(double value, double fromMin, double fromMax, double toMin, double toMax) {
  final double t = inverseLerp(fromMin, fromMax, value);
  return toMin + (toMax - toMin) * t;
}'''),
      ('', 'isNearDuplicate', '''
bool isNearDuplicate(String a, String b, {double threshold = 0.85}) =>
    cosineSimilarity(textToTf(a), textToTf(b)) >= threshold;'''),
      ('StringTextExtensions', 'compressSpaces', '''
final RegExp _consecutiveSpacesRegex = RegExp(r'\\s+');
extension X on String {
  String? compressSpaces({bool trim = true}) {
    if (isEmpty) {
      return null;
    }
    final String replaced = replaceAll(_consecutiveSpacesRegex, ' ');
    return replaced.nullIfEmpty(trimFirst: trim);
  }
}'''),
      ('StringManipulationExtensions', 'removeEndNullable', '''
extension X on String {
  String? removeEndNullable(String? find) => find == null || find.isEmpty
      ? this
      : isEmpty
      ? null
      : (endsWith(find) ? substring(0, length - find.length) : this);
}'''),
      ('StringAnalysisExtensions', 'endsWithPunctuation', '''
extension X on String {
  bool endsWithPunctuation() {
    if (isEmpty || const <String>['.', '?', '!'].isEmpty) {
      return false;
    }
    final String lastChar = last(1);
    return const <String>['.', '?', '!'].any((String e) => e == lastChar);
  }
}'''),
      ('FoldedSortExtension', 'sortedFolded', '''
extension X on List<String> {
  List<String> sortedFolded({bool natural = false}) =>
      List<String>.of(this)..sort((String a, String b) => a.compareStringFolded(b, caseSensitive: false, nullsLast: false, natural: natural));
}'''),
    ];
    for (final (owner, name, flat) in cases) {
      test('$owner.$name', () {
        final fi = _snippet(flat);
        final fh = levelHashes(Expander(fi), fi.fns.first).first.exact;
        final f = get(owner, name);
        final hs = levelHashes(ex, f);
        final hit = hs.where((h) => h.exact == fh).toList();
        expect(hit, isNotEmpty, reason: 'levels: ${hs.map((h) => h.level)}\n${hs.last.text}\n-----\n${levelHashes(Expander(fi), fi.fns.first).first.text}');
        expect(hit.first.level, greaterThan(0));
      }, skip: libDir.existsSync() ? null : 'library not present');
    }
  });
}
