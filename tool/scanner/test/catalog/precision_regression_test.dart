import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

/// Regression tests for low-precision rules found in plans/scanner/VALIDATION.md.
/// A "confident flag" is a finding at or above [_confident]; low-precision
/// rules are kept below it (or disabled) so default reports skip them.
const double _confident = 0.5;

late CatalogMatcher matcher;

List<Finding> scan(String src) => matcher.scanSource(src, 'lib/t.dart');

Iterable<String> confident(String src) =>
    scan(src).where((f) => f.confidence >= _confident).map((f) => f.ruleId);

void main() {
  setUpAll(() async {
    matcher = CatalogMatcher(loadCatalog(await defaultCatalogDir()));
  });

  group('string.orEmpty', () {
    test('null-aware chain receiver is not confidently flagged', () {
      expect(
        confident("String f(A? a) => a?.name ?? '';"),
        isNot(contains('string.orEmpty')),
      );
      expect(
        confident("String f(A? a) => a?.b?.name ?? '';"),
        isNot(contains('string.orEmpty')),
      );
      expect(
        confident("String f(List<String>? a) => a?[0] ?? '';"),
        isNot(contains('string.orEmpty')),
      );
    });
    test('plain identifier still reported (low confidence, review)', () {
      final f = scan("String f(String? v) => v ?? '';")
          .where((x) => x.ruleId == 'string.orEmpty')
          .single;
      expect(f.fix!.edits.single.newText, 'v.orEmpty()');
      expect(f.confidence, lessThan(0.5));
    });
  });

  group('list.addNotNull', () {
    test('Set receiver is not confidently flagged', () {
      expect(
        confident('void f(Set<int> o, int? v) { if (v != null) o.add(v); }'),
        isNot(contains('list.addNotNull')),
      );
      expect(
        confident(
          'void f(Set<int> o, int? v) { if (v != null) { o.add(v); } }',
        ),
        isNot(contains('list.addNotNull')),
      );
    });
    test('List receiver still reported', () {
      final f = scan(
        'void f(List<int> o, int? v) { if (v != null) o.add(v); print(o); }',
      );
      expect(f.where((x) => x.ruleId == 'list.addNotNull'), hasLength(1));
    });
  });

  group('list.containsAny', () {
    test('String/Set contains is not confidently flagged', () {
      expect(
        confident(
          'bool f(List<String> ps, String s) => ps.any((p) => s.contains(p));',
        ),
        isNot(contains('list.containsAny')),
      );
      expect(
        confident(
          'bool f(List<int> xs, Set<int> s) => xs.any((x) => s.contains(x));',
        ),
        isNot(contains('list.containsAny')),
      );
    });
    test('list form is still reported exactly once (by one of the two textually identical rules)', () {
      // `x.any((e) => y.contains(e))` is textually identical for the List rule
      // (list.containsAny, 0.2) and the String rule (string.isContainsAnyInList,
      // 0.8, review). The matcher cannot see declared types, so the stronger
      // rule claims the span and the weaker one is shadowed; `--resolve`
      // downgrades the String rule when the receiver is really a List.
      final f =
          scan(
            'bool f(List<int> a, List<int> b) => a.any((x) => b.contains(x));',
          ).where(
            (x) =>
                x.ruleId == 'list.containsAny' ||
                x.ruleId == 'string.isContainsAnyInList',
          );
      expect(f, hasLength(1));
      expect(f.single.fix!.safety, isNot('safe'));
    });
  });

  group('list.nullIfEmpty', () {
    test('String and Set receivers are not flagged', () {
      expect(
        scan("String? f(String s) => s.isEmpty ? null : s;")
            .map((f) => f.ruleId),
        isNot(contains('list.nullIfEmpty')),
      );
      expect(
        scan('Set<int>? f(Set<int> s) => s.isEmpty ? null : s;')
            .map((f) => f.ruleId),
        isNot(contains('list.nullIfEmpty')),
      );
    });
    test('rule is disabled by default', () {
      expect(
        scan('List<int>? f(List<int> s) => s.isEmpty ? null : s;')
            .map((f) => f.ruleId),
        isNot(contains('list.nullIfEmpty')),
      );
    });
  });

  group('map.orEmpty', () {
    test('Set receiver `?? {}` is not confidently flagged', () {
      expect(
        confident('Set<int> f(Set<int>? s) => s ?? {};'),
        isNot(contains('map.orEmpty')),
      );
    });
    test('Map receiver still reported', () {
      final f = scan('Map<String, int> f(Map<String, int>? m) => m ?? {};');
      expect(f.where((x) => x.ruleId == 'map.orEmpty'), hasLength(1));
    });
  });

  group('high-precision rules are preserved', () {
    test('iterable.none', () {
      expect(
        confident('bool f(List<int> xs) => !xs.any((x) => x > 1);'),
        contains('iterable.none'),
      );
    });
    test('iterable.countWhere', () {
      expect(
        confident('int f(List<int> xs) => xs.where((x) => x > 1).length;'),
        contains('iterable.countWhere'),
      );
    });
    test('string.removeAll', () {
      expect(
        confident("String f(String s) => s.replaceAll('a', '');"),
        contains('string.removeAll'),
      );
    });
  });
}
