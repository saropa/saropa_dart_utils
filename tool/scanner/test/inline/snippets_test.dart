import 'package:saropa_scan/src/inline/inline.dart';
import 'package:test/test.dart';

const String _lib = r'''
extension StringUtilX on String {
  String collapseSpaces() {
    final String t = trim();
    return t.replaceAll(RegExp(r'\s+'), ' ');
  }
  String toSlug() {
    final String s = toLowerCase();
    return s.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  }
  String firstWord() {
    final String t = trim();
    final int i = t.indexOf(' ');
    return i < 0 ? t : t.substring(0, i);
  }
  String slugOfSpaced() => collapseSpaces().toSlug();
}
double lerpD(double a, double b, double t) => a + (b - a) * t;
double unitOf(double a, double b, double v) {
  final double span = b - a;
  return (v - a) / span;
}
double mapRangeD(double v, double f0, double f1, double t0, double t1) {
  final double u = unitOf(f0, f1, v);
  return lerpD(t0, t1, u);
}
int sumList(List<int> xs) {
  var s = 0;
  for (final int x in xs) {
    s += x;
  }
  return s;
}
double meanOf(List<int> xs) {
  if (xs.isEmpty) return 0;
  return sumList(xs) / xs.length;
}
double clampUnit(double v) {
  if (v < 0) return 0;
  if (v > 1) return 1;
  return v;
}
''';

/// (name, expected, source). Expected: libInlined, projectInlined, both,
/// direct, composition (chained; `swapped`, `threeStep`), `nice`/`twoStepMath` are one
/// whole-body sub-method match on a library composite,, composition-unchained, sub-method, none.
/// A trailing `!` marks an expected miss/false positive documented as a limit.
const List<(String, String, String)> snippets = <(String, String, String)>[
  (
    'avg',
    'libraryInlined',
    '''
double avg(List<int> items) {
  if (items.isEmpty) return 0;
  var total = 0;
  for (final int it in items) { total += it; }
  return total / items.length;
}''',
  ),
  (
    'remap',
    'libraryInlined',
    '''
double remap(double x, double a0, double a1, double b0, double b1) {
  final double span = a1 - a0;
  final double u = (x - a0) / span;
  return b0 + (b1 - b0) * u;
}''',
  ),
  (
    'slugify',
    'libraryInlined',
    r'''
String slugify(String s) {
  final String t = s.trim();
  final String c = t.replaceAll(RegExp(r'\s+'), ' ');
  final String l = c.toLowerCase();
  return l.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
}''',
  ),
  (
    'tidy',
    'projectInlined',
    r'''
String _trimIt(String s) => s.trim();
String _squash(String s) => s.replaceAll(RegExp(r'\s+'), ' ');
String tidy(String s) { final String a = _trimIt(s); return _squash(a); }''',
  ),
  (
    'slug',
    'projectInlined',
    r'''
class Fmt {
  String _lower(String s) => s.toLowerCase();
  String slug(String s) { final String l = _lower(s); return l.replaceAll(RegExp(r'[^a-z0-9]+'), '-'); }
}''',
  ),
  (
    'clampIt',
    'none',
    '''
double _lo(double v) { if (v < 0) return 0; return v; }
double clampIt(double v) { final double a = _lo(v); if (a > 1) return 1; return a; }''',
  ),
  (
    'toUnit',
    'direct',
    '''
double toUnit(double v) { if (v < 0) return 0; if (v > 1) return 1; return v; }''',
  ),
  (
    'nice',
    'sub-method',
    r'''
String nice(String s) {
  final String t = s.trim();
  final String c = t.replaceAll(RegExp(r'\s+'), ' ');
  final String l = c.toLowerCase();
  final String r = l.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  print(r);
  return r;
}''',
  ),
  (
    'threeStep',
    'composition',
    r'''
String threeStep(String s) {
  final String t = s.trim();
  final String c = t.replaceAll(RegExp(r'\s+'), ' ');
  final String u = c.trim();
  final int i = u.indexOf(' ');
  final String w = i < 0 ? u : u.substring(0, i);
  final String l = w.toLowerCase();
  final String r = l.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  print(r);
  return r;
}''',
  ),
  (
    'twice',
    'composition-unchained',
    r'''
String twice(String s) {
  final String t = s.trim();
  final String c = t.replaceAll(RegExp(r'\s+'), ' ');
  final String l = c.toLowerCase();
  final String r = l.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  return '$c|$r';
}''',
  ),
  (
    'glued',
    'composition-unchained',
    r'''
String glued(String s, List<String> log) {
  final String t = s.trim();
  final String c = t.replaceAll(RegExp(r'\s+'), ' ');
  log.add(c);
  final String l = c.toLowerCase();
  final String r = l.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  return r;
}''',
  ),
  (
    'bigger',
    'sub-method',
    r'''
String bigger(String s, int n) {
  var k = n * 3 + 1;
  k = k - n;
  final String t = s.trim();
  final String c = t.replaceAll(RegExp(r'\s+'), ' ');
  final String tail = '$c#$k';
  return tail;
}''',
  ),
  (
    'swapped',
    'composition',
    r'''
String swapped(String s) {
  final String l = s.toLowerCase();
  final String r = l.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
  final String t = r.trim();
  final String c = t.replaceAll(RegExp(r'\s+'), ' ');
  print(c);
  return c;
}''',
  ),
  (
    'twoStepMath',
    'sub-method',
    '''
double twoStepMath(double x, double lo, double hi, double lo2, double hi2) {
  final double span = hi - lo;
  final double u = (x - lo) / span;
  final double z = lo2 + (hi2 - lo2) * u;
  print(z);
  return z;
}''',
  ),
  (
    'clampNear1',
    'none',
    '''
double clampNear1(double v) { if (v < 0) return 0; if (v > 2) return 2; return v; }''',
  ),
  (
    'clampNear2',
    'none',
    '''
double clampNear2(double v) { if (v <= 0) return 0; if (v > 1) return 1; return v; }''',
  ),
  (
    'recur',
    'none',
    '''
int _f(int n) => n <= 1 ? 1 : n * _f(n - 1);
int recur(int n) { final int a = _f(n); return a + 1; }''',
  ),
  (
    'external',
    'none',
    r'''
String external(String s) { final String t = externalTrim(s); return t.replaceAll(RegExp(r'\s+'), ' '); }''',
  ),
  (
    'digits',
    'none!',
    r'''
String digits(String s) { final String t = s.trim(); return t.replaceAll(RegExp(r'\d+'), ' '); }''',
  ),
  (
    'impureArg',
    'none',
    r'''
String _lowerOf(String s) => s.toLowerCase();
String impureArg(String Function() read) { final String l = _lowerOf(read()); return l.replaceAll(RegExp(r'[^a-z0-9]+'), '-'); }''',
  ),
];

String classify(String name, String src, FnIndex lib) {
  final proj = FnIndex('proj')..addSource('p.dart', src);
  proj.finish();
  final m = InlineMatcher(proj, lib, minTokens: 6);
  final f = proj.byName[name]!.firstWhere(
    (f) => !f.isPrivate || f.name == name,
  );
  final hits = m
      .matchAll(includeDirect: true)
      .where((x) => x.project.id == f.id)
      .toList();
  if (hits.isNotEmpty) return hits.first.kind.name;
  final cf = CompositionFinder(m, minWindowTokens: 6);
  Composition? best;
  for (final lv in <int>[0, 1]) {
    final c = cf.find(f, level: lv);
    if (c != null && (best == null || c.score > best.score)) best = c;
  }
  if (best == null) return 'none';
  if (best.isComposition)
    return best.chained ? 'composition' : 'composition-unchained';
  return 'sub-method';
}

void main() {
  late FnIndex lib;
  setUpAll(() {
    lib = FnIndex('lib')..addSource('l.dart', _lib);
    lib.finish();
  });
  var hit = 0;
  var fp = 0;
  final rows = <String>[];
  for (final (name, expected, src) in snippets) {
    test('snippet $name -> $expected', () {
      final got = classify(name, src, lib);
      final want = expected.replaceAll('!', '');
      rows.add('$name expected=$expected got=$got');
      if (expected.endsWith('!')) {
        // documented false positive / miss: record, do not assert equality
        fp = got == 'none'
            ? fp
            : fp + 1; // expected miss/FP recorded, not asserted
        return;
      }
      if (got == want) hit++;
      expect(got, want);
    });
  }
  tearDownAll(() {
    // ignore: avoid_print
    print(
      'SNIPPETS exact=$hit/${snippets.length} documentedFalsePositives=$fp\n${rows.join('\n')}',
    );
  });
}
