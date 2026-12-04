// Positive + near-miss negative fixture for every rule in
// assets/catalog/seeds_collections.json. Run from the scanner package root.
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

/// One rule fixture: [pos] must produce exactly one finding of [id] whose fix
/// text is [newText] (null = message-only rule); [neg] must produce none.
class CollCase {
  const CollCase(this.id, this.pattern, this.pos, this.newText, this.neg);
  final String id;
  final String pattern;
  final String pos;
  final String? newText;
  final String neg;
}

const List<String> _tiers = <String>['safe', 'review'];

late List<CatalogEntry> entries;
late CatalogMatcher matcher;

CatalogEntry entryFor(CollCase c) =>
    entries.singleWhere((e) => e.id == c.id && e.pattern == c.pattern);

List<Finding> scan(String src) => matcher.scanSource(src, 'lib/t.dart');

String applyEdit(String src, Edit e) {
  final info = parseString(content: src, throwIfDiagnostics: false).lineInfo;
  final from =
      info.getOffsetOfLine(e.range.startLine - 1) + e.range.startCol - 1;
  final to = info.getOffsetOfLine(e.range.endLine - 1) + e.range.endCol - 1;
  return src.replaceRange(from, to, e.newText);
}

void main() {
  setUpAll(() {
    final file = File('assets/catalog/seeds_collections.json');
    final decoded = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    entries = (decoded['entries'] as List<dynamic>)
        .map((e) => CatalogEntry.fromJson(e as Map<String, dynamic>))
        .toList();
    // Isolated from other catalog files so overlap resolution does not hide a rule.
    matcher = CatalogMatcher(entries);
  });

  test('catalog file is well formed', () {
    expect(entries.length, greaterThanOrEqualTo(60));
    final keys = <String>{};
    for (final e in entries) {
      expect(e.matcher, 'tokens', reason: e.id);
      expect(_tiers, contains(e.safety), reason: e.id);
      expect(e.confidence, inInclusiveRange(0.3, 1.0), reason: e.id);
      expect(e.message, isNotEmpty, reason: e.id);
      expect(e.import, startsWith('package:saropa_dart_utils/'), reason: e.id);
      expect(
        keys.add('${e.id}|${e.pattern}'),
        isTrue,
        reason: 'duplicate ${e.id} ${e.pattern}',
      );
      if (e.safety == 'safe')
        expect(e.confidence, greaterThanOrEqualTo(0.45), reason: e.id);
    }
  });

  test('every entry has a fixture', () {
    final fixtured = _cases.map((c) => '${c.id}|${c.pattern}').toSet();
    for (final e in entries) {
      expect(
        fixtured,
        contains('${e.id}|${e.pattern}'),
        reason: 'no fixture for ${e.id} ${e.pattern}',
      );
    }
    expect(_cases.length, entries.length);
  });

  test('imports and util members exist in lib/ when the repo is available', () {
    final libDir =
        <String>['../../lib', '../lib', 'lib'].map(Directory.new).firstWhere(
              (d) => File('${d.path}/list/list_extensions.dart').existsSync(),
              orElse: () => Directory('/nonexistent'),
            );
    if (!libDir.existsSync()) {
      markTestSkipped('saropa_dart_utils lib/ not found next to the scanner');
      return;
    }
    for (final e in entries) {
      final rel = e.import.substring('package:saropa_dart_utils/'.length);
      final f = File('${libDir.path}/$rel');
      expect(f.existsSync(), isTrue, reason: '${e.id}: missing ${e.import}');
      final text = f.readAsStringSync();
      final parts = e.util.split('.');
      expect(parts, hasLength(2), reason: e.id);
      expect(
        text,
        contains('extension ${parts[0]}'),
        reason: '${e.id}: ${parts[0]} not in $rel',
      );
      expect(
        text,
        contains(parts[1]),
        reason: '${e.id}: ${parts[1]} not in $rel',
      );
    }
  });

  for (final c in _cases) {
    final entry = c.pattern; // used for naming only
    group('${c.id} :: $entry', () {
      test('positive', () {
        final fs = scan(c.pos).where((f) => f.ruleId == c.id).toList();
        expect(
          fs,
          hasLength(1),
          reason: 'expected exactly one ${c.id} finding in: ${c.pos}',
        );
        final f = fs.single;
        final e = entryFor(c);
        expect(f.confidence, e.confidence);
        if (c.newText == null) {
          expect(f.fix, isNull);
          return;
        }
        final fix = f.fix!;
        expect(fix.safety, e.safety);
        expect(fix.edits.single.newText, c.newText);
        expect(fix.addImports, <String>[e.import]);
        final fixed = applyEdit(c.pos, fix.edits.single);
        expect(
          parseString(content: fixed, throwIfDiagnostics: false).errors,
          isEmpty,
          reason: 'fixed code must parse: $fixed',
        );
      });

      test('negative near-miss', () {
        expect(
          scan(c.neg).where((f) => f.ruleId == c.id),
          isEmpty,
          reason: c.neg,
        );
      });
    });
  }

  // BUG-039: ensureKey's ifAbsent is a synchronous V Function(), so an
  // awaited value cannot move into it; no finding (and no message) at all.
  test('map.ensureKey is not reported when the value awaits', () {
    const sources = <String>[
      'Future<void> f(Map<String, int> m, Future<int> Function() h) async { if (!m.containsKey(\'k\')) m[\'k\'] = await h(); }',
      'Future<void> f(Map<String, int> m, Future<int> Function() h) async { if (!m.containsKey(\'k\')) { m[\'k\'] = await h(); } }',
    ];
    for (final src in sources) {
      expect(
        scan(src).where((f) => f.ruleId == 'map.ensureKey'),
        isEmpty,
        reason: src,
      );
    }
  });

  // A call without await stays allowed: the lazy closure is the point.
  test('map.ensureKey still fires for a synchronous call', () {
    const src =
        'void f(Map<String, int> m, int Function() h) { if (!m.containsKey(\'k\')) m[\'k\'] = h(); }';
    final fs = scan(src).where((f) => f.ruleId == 'map.ensureKey').toList();
    expect(fs, hasLength(1));
    expect(fs.single.fix?.edits.single.newText, "m.ensureKey('k', () => h());");
  });

  // BUG-039: countWhere is declared on Iterable<T extends Object>, so a
  // List<int?> receiver does not compile; the fix must need review.
  test('iterable.countWhere is a review fix', () {
    const src =
        'int f(List<int?> a) => a.where((e) => e == null).toList().length;';
    final fs = scan(src).where((f) => f.ruleId == 'iterable.countWhere');
    expect(fs.single.fix?.safety, 'review');
  });
}

const List<CollCase> _cases = <CollCase>[
  CollCase(
    r'''list.getOrNull''',
    r'''$2 >= 0 && $2 < $1.length ? $1[$2] : null''',
    r'''int? f(List<int> a, int i) => i >= 0 && i < a.length ? a[i] : null;''',
    r'''a.getOrNull(i)''',
    r'''int? f(List<int> a, int i) => i >= 0 && i < a.length ? a[i + 1] : null;''',
  ),
  CollCase(
    r'''list.getOrNull''',
    r'''$2 < $1.length && $2 >= 0 ? $1[$2] : null''',
    r'''int? f(List<int> a, int i) => i < a.length && i >= 0 ? a[i] : null;''',
    r'''a.getOrNull(i)''',
    r'''int? f(List<int> a, int i) => i < a.length && i > 0 ? a[i] : null;''',
  ),
  CollCase(
    r'''list.getOrNull''',
    r'''$2 >= 0 && $1.length > $2 ? $1[$2] : null''',
    r'''int? f(List<int> a, int i) => i >= 0 && a.length > i ? a[i] : null;''',
    r'''a.getOrNull(i)''',
    r'''int? f(List<int> a, int i) => i >= 1 && a.length > i ? a[i] : null;''',
  ),
  CollCase(
    r'''list.getOrNull''',
    r'''$1.length > $2 ? $1[$2] : null''',
    r'''int? f(List<int> a, int i) => a.length > i ? a[i] : null;''',
    r'''a.getOrNull(i)''',
    r'''int f(List<int> a, int i) => a.length > i ? a[i] : -1;''',
  ),
  CollCase(
    r'''list.getOrNull''',
    r'''$2 < $1.length ? $1[$2] : null''',
    r'''int? f(List<int> a, int i) => i < a.length ? a[i] : null;''',
    r'''a.getOrNull(i)''',
    r'''int f(List<int> a, int i) => i < a.length ? a[i] : 0;''',
  ),
  CollCase(
    r'''list.itemAt''',
    r'''$2 != null && $2 >= 0 && $2 < $1.length ? $1[$2] : null''',
    r'''int? f(List<int> a, int? i) => i != null && i >= 0 && i < a.length ? a[i] : null;''',
    r'''a.itemAt(i)''',
    r'''int? f(List<int> a, int? i) => i != null && i > 0 && i < a.length ? a[i] : null;''',
  ),
  CollCase(
    r'''list.secondOrNull''',
    r'''$1.length > 1 ? $1[1] : null''',
    r'''int? f(List<int> a) => a.length > 1 ? a[1] : null;''',
    r'''a.secondOrNull''',
    r'''int? f(List<int> a) => a.length > 2 ? a[1] : null;''',
  ),
  CollCase(
    r'''list.secondOrNull''',
    r'''$1.length >= 2 ? $1[1] : null''',
    r'''int? f(List<int> a) => a.length >= 2 ? a[1] : null;''',
    r'''a.secondOrNull''',
    r'''int? f(List<int> a) => a.length >= 2 ? a[0] : null;''',
  ),
  CollCase(
    r'''list.thirdOrNull''',
    r'''$1.length > 2 ? $1[2] : null''',
    r'''int? f(List<int> a) => a.length > 2 ? a[2] : null;''',
    r'''a.thirdOrNull''',
    r'''int? f(List<int> a) => a.length > 3 ? a[2] : null;''',
  ),
  CollCase(
    r'''list.thirdOrNull''',
    r'''$1.length >= 3 ? $1[2] : null''',
    r'''int? f(List<int> a) => a.length >= 3 ? a[2] : null;''',
    r'''a.thirdOrNull''',
    r'''int? f(List<int> a) => a.length >= 3 ? a[1] : null;''',
  ),
  CollCase(
    r'''list.singleOrNull''',
    r'''$1.length == 1 ? $1.single : null''',
    r'''int? f(List<int> a) => a.length == 1 ? a.single : null;''',
    r'''a.singleOrNull''',
    r'''int? f(List<int> a) => a.length == 2 ? a.single : null;''',
  ),
  CollCase(
    r'''list.singleOrNull''',
    r'''$1.length == 1 ? $1.first : null''',
    r'''int? f(List<int> a) => a.length == 1 ? a.first : null;''',
    r'''a.singleOrNull''',
    r'''int? f(List<int> a) => a.length == 1 ? a.first : 0;''',
  ),
  CollCase(
    r'''list.singleOrNull''',
    r'''$1.length == 1 ? $1[0] : null''',
    r'''int? f(List<int> a) => a.length == 1 ? a[0] : null;''',
    r'''a.singleOrNull''',
    r'''int? f(List<int> a) => a.length == 1 ? a[1] : null;''',
  ),
  CollCase(
    r'''list.lastOrNull''',
    r'''$1.isEmpty ? null : $1.last''',
    r'''int? f(List<int> a) => a.isEmpty ? null : a.last;''',
    r'''a.lastOrNull''',
    r'''int? f(List<int> a) => a.isEmpty ? null : a.first;''',
  ),
  CollCase(
    r'''list.lastOrNull''',
    r'''$1.length > 0 ? $1.last : null''',
    r'''int? f(List<int> a) => a.length > 0 ? a.last : null;''',
    r'''a.lastOrNull''',
    r'''int? f(List<int> a) => a.length > 1 ? a.last : null;''',
  ),
  CollCase(
    r'''list.lastOrNull''',
    r'''$1.isNotEmpty ? $1[$1.length - 1] : null''',
    r'''int? f(List<int> a) => a.isNotEmpty ? a[a.length - 1] : null;''',
    r'''a.lastOrNull''',
    r'''int? f(List<int> a) => a.isNotEmpty ? a[a.length - 2] : null;''',
  ),
  CollCase(
    r'''list.lastOrNull''',
    r'''$1.isEmpty ? null : $1[$1.length - 1]''',
    r'''int? f(List<int> a) => a.isEmpty ? null : a[a.length - 1];''',
    r'''a.lastOrNull''',
    r'''int f(List<int> a) => a.isEmpty ? 0 : a[a.length - 1];''',
  ),
  CollCase(
    r'''list.isListNullOrEmpty''',
    r'''$1?.isEmpty ?? true''',
    r'''bool f(List<int>? a) => a?.isEmpty ?? true;''',
    r'''a.isListNullOrEmpty''',
    r'''bool f(List<int>? a) => a?.isEmpty ?? false;''',
  ),
  CollCase(
    r'''list.isNotListNullOrEmpty''',
    r'''$1 != null && $1.isNotEmpty''',
    r'''bool f(List<int>? a) => a != null && a.isNotEmpty;''',
    r'''a.isNotListNullOrEmpty''',
    r'''bool f(List<int>? a, List<int>? b) => a != null && b!.isNotEmpty;''',
  ),
  CollCase(
    r'''list.isNotListNullOrEmpty''',
    r'''$1?.isNotEmpty ?? false''',
    r'''bool f(List<int>? a) => a?.isNotEmpty ?? false;''',
    r'''a.isNotListNullOrEmpty''',
    r'''bool f(List<int>? a) => a?.isNotEmpty ?? true;''',
  ),
  CollCase(
    r'''list.isNotListNullOrEmpty''',
    r'''$1?.isNotEmpty == true''',
    r'''bool f(List<int>? a) => a?.isNotEmpty == true;''',
    r'''a.isNotListNullOrEmpty''',
    r'''bool f(List<int>? a) => a?.isNotEmpty == false;''',
  ),
  CollCase(
    r'''list.orDefault''',
    r'''$1.isEmpty ? $2 : $1''',
    r'''List<int> f(List<int> a, List<int> d) => a.isEmpty ? d : a;''',
    r'''a.orDefault(d)''',
    r'''List<int> f(List<int> a, List<int> b, List<int> d) => a.isEmpty ? d : b;''',
  ),
  CollCase(
    r'''list.orDefault''',
    r'''$1.isNotEmpty ? $1 : $2''',
    r'''List<int> f(List<int> a, List<int> d) => a.isNotEmpty ? a : d;''',
    r'''a.orDefault(d)''',
    r'''List<int> f(List<int> a, List<int> b, List<int> d) => a.isNotEmpty ? b : d;''',
  ),
  CollCase(
    r'''list.nullIfEmpty''',
    r'''$1.isNotEmpty ? $1 : null''',
    r'''List<int>? f(List<int> a) => a.isNotEmpty ? a : null;''',
    r'''a.nullIfEmpty()''',
    r'''List<int>? f(List<int> a, List<int> b) => a.isNotEmpty ? b : null;''',
  ),
  CollCase(
    r'''list.firstOrCompute''',
    r'''$1.isEmpty ? $2 : $1.first''',
    r'''int f(List<int> a, int d) => a.isEmpty ? d : a.first;''',
    r'''a.firstOrCompute(() => d)''',
    r'''int f(List<int> a, int d) => a.isEmpty ? d : a.last;''',
  ),
  CollCase(
    r'''list.firstOrCompute''',
    r'''$1.isNotEmpty ? $1.first : $2''',
    r'''int f(List<int> a, int d) => a.isNotEmpty ? a.first : d;''',
    r'''a.firstOrCompute(() => d)''',
    r'''int f(List<int> a, int d) => a.isNotEmpty ? a.last : d;''',
  ),
  CollCase(
    r'''list.toListIfNotNull''',
    r'''$1 != null ? [$1] : null''',
    r'''List<int>? f(int? x) => x != null ? [x] : null;''',
    r'''x.toListIfNotNull()''',
    r'''List<int>? f(int? x) => x != null ? [x, x] : null;''',
  ),
  CollCase(
    r'''list.toListIfNotNull''',
    r'''$1 == null ? null : [$1]''',
    r'''List<int>? f(int? x) => x == null ? null : [x];''',
    r'''x.toListIfNotNull()''',
    r'''List<int> f(int? x) => x == null ? [] : [x!];''',
  ),
  CollCase(
    r'''iterable.chunks''',
    r'''List.generate(($1.length / $2).ceil(), ($3) => $1.skip($3 * $2).take($2).toList())''',
    r'''List<List<int>> f(List<int> a, int n) => List.generate((a.length / n).ceil(), (i) => a.skip(i * n).take(n).toList());''',
    r'''a.chunks(n).toList()''',
    r'''List<List<int>> f(List<int> a, int n) => List.generate((a.length / n).ceil(), (i) => a.skip(i * n).take(n + 1).toList());''',
  ),
  CollCase(
    r'''iterable.chunks''',
    r'''[for (var $3 = 0; $3 < $1.length; $3 += $2) $1.skip($3).take($2).toList()]''',
    r'''List<List<int>> f(List<int> a, int n) => [for (var i = 0; i < a.length; i += n) a.skip(i).take(n).toList()];''',
    r'''a.chunks(n).toList()''',
    r'''List<List<int>> f(List<int> a, int n) => [for (var i = 0; i < a.length; i += n) a.skip(i).take(2).toList()];''',
  ),
  CollCase(
    r'''iterable.slidingWindow''',
    r'''[for (var $3 = 0; $3 + $2 <= $1.length; $3++) $1.sublist($3, $3 + $2)]''',
    r'''List<List<int>> f(List<int> a, int n) => [for (var i = 0; i + n <= a.length; i++) a.sublist(i, i + n)];''',
    r'''a.slidingWindow(n).toList()''',
    r'''List<List<int>> f(List<int> a, int n) => [for (var i = 0; i + n < a.length; i++) a.sublist(i, i + n)];''',
  ),
  CollCase(
    r'''iterable.slidingWindow''',
    r'''List.generate($1.length - $2 + 1, ($3) => $1.sublist($3, $3 + $2))''',
    r'''List<List<int>> f(List<int> a, int n) => List.generate(a.length - n + 1, (i) => a.sublist(i, i + n));''',
    r'''a.slidingWindow(n).toList()''',
    r'''List<List<int>> f(List<int> a, int n) => List.generate(a.length - n, (i) => a.sublist(i, i + n));''',
  ),
  CollCase(
    r'''iterable.takeEveryNth''',
    r'''[for (var $3 = 0; $3 < $1.length; $3 += $2) $1[$3]]''',
    r'''List<int> f(List<int> a, int n) => [for (var i = 0; i < a.length; i += n) a[i]];''',
    r'''a.takeEveryNth(n).toList()''',
    r'''List<int> f(List<int> a, int n) => [for (var i = 0; i < a.length; i++) a[i]];''',
  ),
  CollCase(
    r'''list.toUnique''',
    r'''$1.toSet().toList()''',
    r'''List<int> f(List<int> a) => a.toSet().toList();''',
    r'''a.toUnique(ignoreNulls: false)''',
    r'''List<int> f(List<int> a) => a.toList();''',
  ),
  CollCase(
    r'''list.toUnique''',
    r'''List.of($1.toSet())''',
    r'''List<int> f(List<int> a) => List.of(a.toSet());''',
    r'''a.toUnique(ignoreNulls: false)''',
    r'''List<int> f(List<int> a) => List.of(a.reversed);''',
  ),
  CollCase(
    r'''list.toUnique''',
    r'''[...$1.toSet()]''',
    r'''List<int> f(List<int> a) => [...a.toSet()];''',
    r'''a.toUnique(ignoreNulls: false)''',
    r'''List<int> f(List<int> a) => [...a.toList()];''',
  ),
  CollCase(
    r'''iterable.groupBy''',
    r'''groupBy($1, $A)''',
    r'''Map<String, List<Item>> f(List<Item> a) => groupBy(a, (e) => e.k);''',
    r'''a.groupBy((e) => e.k)''',
    r'''Map<String, List<Item>> f(Helper h, List<Item> a) => h.groupBy(a, (e) => e.k);''',
  ),
  CollCase(
    r'''iterable.flatten''',
    r'''$1.expand(($2) => $2).toList()''',
    r'''List<int> f(List<List<int>> a) => a.expand((e) => e).toList();''',
    r'''a.flatten().toList()''',
    r'''List<int> f(List<Item> a) => a.expand((e) => e.items).toList();''',
  ),
  CollCase(
    r'''iterable.flatten''',
    r'''$1.expand($2 => $2).toList()''',
    r'''List<int> f(List<List<int>> a) => a.expand(e => e).toList();''',
    r'''a.flatten().toList()''',
    r'''List<int> f(List<Item> a) => a.expand(e => e.items).toList();''',
  ),
  CollCase(
    r'''iterable.flatten''',
    r'''$1.expand($2 => $2)''',
    r'''Iterable<int> f(List<List<int>> a) => a.expand(e => e);''',
    r'''a.flatten()''',
    r'''Iterable<int> f(List<Item> a) => a.expand(e => e.items);''',
  ),
  CollCase(
    r'''iterable.flatten''',
    r'''[for (final $2 in $1) ...$2]''',
    r'''List<int> f(List<List<int>> a) => [for (final e in a) ...e];''',
    r'''a.flatten().toList()''',
    r'''List<int> f(List<Item> a) => [for (final e in a) ...e.items];''',
  ),
  CollCase(
    r'''iterable.flatten''',
    r'''[for (final $2 in $1) for (final $3 in $2) $3]''',
    r'''List<int> f(List<List<int>> a) => [for (final e in a) for (final x in e) x];''',
    r'''a.flatten().toList()''',
    r'''List<int> f(List<List<int>> a) => [for (final e in a) for (final x in e) x + 1];''',
  ),
  CollCase(
    r'''num.sum''',
    r'''$1.fold<num>(0, ($2, $3) => $2 + $3)''',
    r'''num f(List<num> a) => a.fold<num>(0, (s, e) => s + e);''',
    r'''a.sum''',
    r'''num f(List<num> a) => a.fold<num>(1, (s, e) => s + e);''',
  ),
  CollCase(
    r'''num.sum''',
    r'''$1.fold(0, ($2, $3) => $2 + $3)''',
    r'''int f(List<int> a) => a.fold(0, (s, e) => s + e);''',
    r'''a.sum''',
    r'''int f(List<int> a) => a.fold(0, (s, e) => s + e + 1);''',
  ),
  CollCase(
    r'''num.sum''',
    r'''$1.fold(0.0, ($2, $3) => $2 + $3)''',
    r'''double f(List<double> a) => a.fold(0.0, (s, e) => s + e);''',
    r'''a.sum''',
    r'''double f(List<double> a) => a.fold(0.0, (s, e) => s * e);''',
  ),
  CollCase(
    r'''iterable.sumBy''',
    r'''$1.fold<num>(0, ($2, $3) => $2 + $A)''',
    r'''num f(List<Item> a) => a.fold<num>(0, (s, e) => s + e.price);''',
    r'''a.sumBy((e) => e.price)''',
    r'''num f(List<Item> a) => a.fold<num>(0, (s, e) => e.price + s * 2);''',
  ),
  CollCase(
    r'''iterable.sumBy''',
    r'''$1.map(($2) => $A).fold<num>(0, ($3, $4) => $3 + $4)''',
    r'''num f(List<Item> a) => a.map((e) => e.price).fold<num>(0, (s, p) => s + p);''',
    r'''a.sumBy((e) => e.price)''',
    r'''num f(List<Item> a) => a.map((e) => e.price).fold<num>(0, (s, p) => s * p);''',
  ),
  CollCase(
    r'''iterable.sumBy''',
    r'''$1.fold(0, ($2, $3) => $2 + $A)''',
    r'''int f(List<Item> a) => a.fold(0, (s, e) => s + e.count);''',
    r'''a.sumBy((e) => e.count)''',
    r'''int f(List<Item> a) => a.fold(0, (s, e) => e.count + s);''',
  ),
  CollCase(
    r'''iterable.sumBy''',
    r'''$1.map(($2) => $A).reduce(($3, $4) => $3 + $4)''',
    r'''num f(List<Item> a) => a.map((e) => e.price).reduce((x, y) => x + y);''',
    r'''a.sumBy((e) => e.price)''',
    r'''num f(List<Item> a) => a.map((e) => e.price).reduce((x, y) => x * y);''',
  ),
  CollCase(
    r'''iterable.sumBy''',
    r'''$1.map(($2) => $A).sum''',
    r'''num f(List<Item> a) => a.map((e) => e.price).sum;''',
    r'''a.sumBy((e) => e.price)''',
    r'''num f(List<Item> a) => a.map((e) => e.price).first;''',
  ),
  CollCase(
    r'''num.average''',
    r'''$1.fold<num>(0, ($2, $3) => $2 + $3) / $1.length''',
    r'''double f(List<num> a) => a.fold<num>(0, (s, e) => s + e) / a.length;''',
    r'''a.average''',
    r'''double f(List<num> a, List<num> b) => a.fold<num>(0, (s, e) => s + e) / b.length;''',
  ),
  CollCase(
    r'''num.average''',
    r'''$1.reduce(($2, $3) => $2 + $3) / $1.length''',
    r'''double f(List<num> a) => a.reduce((s, e) => s + e) / a.length;''',
    r'''a.average''',
    r'''double f(List<num> a) => a.reduce((s, e) => s + e) / 2;''',
  ),
  CollCase(
    r'''iterable.averageBy''',
    r'''$1.map(($2) => $A).average''',
    r'''double f(List<Item> a) => a.map((e) => e.price).average;''',
    r'''a.averageBy((e) => e.price)''',
    r'''double f(List<Item> a) => a.map((e) => e.price).first;''',
  ),
  CollCase(
    r'''iterable.maxBy''',
    r'''$1.reduce(($2, $3) => $2.$4 >= $3.$4 ? $2 : $3)''',
    r'''Item f(List<Item> a) => a.reduce((x, y) => x.p >= y.p ? x : y);''',
    r'''a.maxBy((x) => x.p)''',
    r'''Item f(List<Item> a) => a.reduce((x, y) => x.p > y.p ? x : y);''',
  ),
  CollCase(
    r'''iterable.minBy''',
    r'''$1.reduce(($2, $3) => $2.$4 <= $3.$4 ? $2 : $3)''',
    r'''Item f(List<Item> a) => a.reduce((x, y) => x.p <= y.p ? x : y);''',
    r'''a.minBy((x) => x.p)''',
    r'''Item f(List<Item> a) => a.reduce((x, y) => x.p < y.p ? x : y);''',
  ),
  CollCase(
    r'''iterable.sortBy''',
    r'''$1.toList()..sort(($2, $3) => $2.$4.compareTo($3.$4))''',
    r'''List<P> f(List<P> a) => a.toList()..sort((x, y) => x.n.compareTo(y.n));''',
    r'''a.sortBy((x) => x.n)''',
    r'''List<P> f(List<P> a) => a.toList()..sort((x, y) => y.n.compareTo(x.n));''',
  ),
  CollCase(
    r'''iterable.sortBy''',
    r'''List.of($1)..sort(($2, $3) => $2.$4.compareTo($3.$4))''',
    r'''List<P> f(List<P> a) => List.of(a)..sort((x, y) => x.n.compareTo(y.n));''',
    r'''a.sortBy((x) => x.n)''',
    r'''List<P> f(List<P> a) => List.of(a)..sort((x, y) => y.n.compareTo(x.n));''',
  ),
  CollCase(
    r'''iterable.sortBy''',
    r'''[...$1]..sort(($2, $3) => $2.$4.compareTo($3.$4))''',
    r'''List<P> f(List<P> a) => [...a]..sort((x, y) => x.n.compareTo(y.n));''',
    r'''a.sortBy((x) => x.n)''',
    r'''List<P> f(List<P> a) => [...a]..sort((x, y) => y.n.compareTo(x.n));''',
  ),
  CollCase(
    r'''iterable.sortBy''',
    r'''$1.sort(($2, $3) => $2.$4.compareTo($3.$4))''',
    r'''void f(List<P> a) { a.sort((x, y) => x.n.compareTo(y.n)); }''',
    null,
    r'''void f(List<P> a) { a.sort((x, y) => x.n.compareTo(y.m)); }''',
  ),
  CollCase(
    r'''iterable.takeLast''',
    r'''$1.skip($1.length - $2).toList()''',
    r'''List<int> f(List<int> a, int n) => a.skip(a.length - n).toList();''',
    r'''a.takeLast(n)''',
    r'''List<int> f(List<int> a, List<int> b, int n) => a.skip(b.length - n).toList();''',
  ),
  CollCase(
    r'''iterable.dropLast''',
    r'''$1.take($1.length - $2).toList()''',
    r'''List<int> f(List<int> a, int n) => a.take(a.length - n).toList();''',
    r'''a.dropLast(n)''',
    r'''List<int> f(List<int> a, List<int> b, int n) => a.take(b.length - n).toList();''',
  ),
  CollCase(
    r'''list.limit''',
    r'''$1.length > $2 ? $1.take($2).toList() : $1''',
    r'''List<int> f(List<int> a, int n) => a.length > n ? a.take(n).toList() : a;''',
    r'''a.limit(n)''',
    r'''List<int> f(List<int> a, int n) => a.length > n ? a.take(n).toList() : <int>[];''',
  ),
  CollCase(
    r'''iterable.difference''',
    r'''$1.where(($2) => !$3.contains($2)).toList()''',
    r'''List<int> f(List<int> a, List<int> b) => a.where((e) => !b.contains(e)).toList();''',
    r'''a.difference(b)''',
    r'''List<int> f(List<int> a, List<int> b) => a.where((e) => !b.contains(e + 1)).toList();''',
  ),
  CollCase(
    r'''iterable.intersection''',
    r'''$1.where(($2) => $3.contains($2)).toList()''',
    r'''List<int> f(List<int> a, List<int> b) => a.where((e) => b.contains(e)).toList();''',
    r'''a.intersection(b)''',
    r'''List<int> f(List<int> a, List<int> b) => a.where((e) => b.contains(e + 1)).toList();''',
  ),
  CollCase(
    r'''iterable.union''',
    r'''[...$1, ...$2].toSet().toList()''',
    r'''List<int> f(List<int> a, List<int> b) => [...a, ...b].toSet().toList();''',
    r'''a.union(b)''',
    r'''List<int> f(List<int> a, List<int> b) => [...a, ...b].toList();''',
  ),
  CollCase(
    r'''iterable.union''',
    r'''$1.toSet().union($2.toSet()).toList()''',
    r'''List<int> f(List<int> a, List<int> b) => a.toSet().union(b.toSet()).toList();''',
    r'''a.union(b)''',
    r'''List<int> f(List<int> a, List<int> b) => a.toSet().union(b.toSet()).length.toString().codeUnits;''',
  ),
  CollCase(
    r'''iterable.symmetricDifference''',
    r'''[...$1.toSet().difference($2.toSet()), ...$2.toSet().difference($1.toSet())]''',
    r'''List<int> f(List<int> a, List<int> b) => [...a.toSet().difference(b.toSet()), ...b.toSet().difference(a.toSet())];''',
    r'''a.symmetricDifference(b)''',
    r'''List<int> f(List<int> a, List<int> b) => [...a.toSet().difference(b.toSet()), ...a.toSet().difference(b.toSet())];''',
  ),
  CollCase(
    r'''iterable.none''',
    r'''$1.where($A).isEmpty''',
    r'''bool f(List<int> a) => a.where((e) => e > 1).isEmpty;''',
    r'''a.none((e) => e > 1)''',
    r'''bool f(List<int> a) => a.where((e) => e > 1).isNotEmpty;''',
  ),
  CollCase(
    r'''iterable.none''',
    r'''$1.where($A).length == 0''',
    r'''bool f(List<int> a) => a.where((e) => e > 1).length == 0;''',
    r'''a.none((e) => e > 1)''',
    r'''bool f(List<int> a) => a.where((e) => e > 1).length == 1;''',
  ),
  CollCase(
    r'''iterable.countWhere''',
    r'''$1.where($A).toList().length''',
    r'''int f(List<int> a) => a.where((e) => e > 1).toList().length;''',
    r'''a.countWhere((e) => e > 1)''',
    r'''int f(List<int> a) => a.where((e) => e > 1).toList().first;''',
  ),
  CollCase(
    r'''iterable.firstWhereOrElse''',
    r'''$1.firstWhere($A, orElse: () => $2)''',
    r'''int f(List<int> a, int d) => a.firstWhere((e) => e > 1, orElse: () => d);''',
    r'''a.firstWhereOrElse((e) => e > 1, d)''',
    r'''int f(List<int> a) => a.firstWhere((e) => e > 1);''',
  ),
  CollCase(
    r'''iterable.lastWhereOrElse''',
    r'''$1.lastWhere($A, orElse: () => $2)''',
    r'''int f(List<int> a, int d) => a.lastWhere((e) => e > 1, orElse: () => d);''',
    r'''a.lastWhereOrElse((e) => e > 1, d)''',
    r'''int f(List<int> a) => a.lastWhere((e) => e > 1);''',
  ),
  CollCase(
    r'''iterable.mapNotNull''',
    r'''$1.map(($2) => $A).whereNotNull()''',
    r'''Iterable<int> f(List<Item> a) => a.map((e) => e.n).whereNotNull();''',
    r'''a.mapNotNull((e) => e.n)''',
    r'''Iterable<int?> f(List<Item> a) => a.map((e) => e.n);''',
  ),
  CollCase(
    r'''iterable.mapNotNull''',
    r'''$1.map(($2) => $A).where(($3) => $3 != null)''',
    r'''Iterable<int?> f(List<Item> a) => a.map((e) => e.n).where((v) => v != null);''',
    r'''a.mapNotNull((e) => e.n)''',
    r'''Iterable<int?> f(List<Item> a) => a.map((e) => e.n).where((v) => v != 0);''',
  ),
  CollCase(
    r'''iterable.whereNotNull''',
    r'''$1.where(($2) => $2 != null).map(($3) => $3!)''',
    r'''Iterable<int> f(List<int?> a) => a.where((e) => e != null).map((v) => v!);''',
    r'''a.whereNotNull()''',
    r'''Iterable<int?> f(List<int?> a) => a.where((e) => e != null).map((v) => v);''',
  ),
  CollCase(
    r'''iterable.allEqual''',
    r'''$1.toSet().length <= 1''',
    r'''bool f(List<int> a) => a.toSet().length <= 1;''',
    r'''a.allEqual''',
    r'''bool f(List<int> a) => a.toSet().length <= 2;''',
  ),
  CollCase(
    r'''iterable.allEqual''',
    r'''$1.toSet().length < 2''',
    r'''bool f(List<int> a) => a.toSet().length < 2;''',
    r'''a.allEqual''',
    r'''bool f(List<int> a) => a.toSet().length < 3;''',
  ),
  CollCase(
    r'''iterable.allEqual''',
    r'''$1.every(($2) => $2 == $1.first)''',
    r'''bool f(List<int> a) => a.every((e) => e == a.first);''',
    r'''a.allEqual''',
    r'''bool f(List<int> a, List<int> b) => a.every((e) => e == b.first);''',
  ),
  CollCase(
    r'''iterable.allEqual''',
    r'''$1.toSet().length == 1''',
    r'''bool f(List<int> a) => a.toSet().length == 1;''',
    r'''a.allEqual''',
    r'''bool f(List<int> a) => a.toSet().length == 2;''',
  ),
  CollCase(
    r'''list.consecutivePairs''',
    r'''[for (var $3 = 0; $3 < $1.length - 1; $3++) ($1[$3], $1[$3 + 1])]''',
    r'''List<(int, int)> f(List<int> a) => [for (var i = 0; i < a.length - 1; i++) (a[i], a[i + 1])];''',
    r'''a.consecutivePairs()''',
    r'''List<(int, int)> f(List<int> a) => [for (var i = 0; i < a.length - 1; i++) (a[i], a[i + 2])];''',
  ),
  CollCase(
    r'''list.consecutivePairs''',
    r'''[for (int $3 = 0; $3 < $1.length - 1; $3++) ($1[$3], $1[$3 + 1])]''',
    r'''List<(int, int)> f(List<int> a) => [for (int i = 0; i < a.length - 1; i++) (a[i], a[i + 1])];''',
    r'''a.consecutivePairs()''',
    r'''List<(int, int)> f(List<int> a) => [for (int i = 0; i < a.length; i++) (a[i], a[i + 1])];''',
  ),
  CollCase(
    r'''list.consecutivePairs''',
    r'''List.generate($1.length - 1, ($2) => ($1[$2], $1[$2 + 1]))''',
    r'''List<(int, int)> f(List<int> a) => List.generate(a.length - 1, (i) => (a[i], a[i + 1]));''',
    r'''a.consecutivePairs()''',
    r'''List<(int, int)> f(List<int> a) => List.generate(a.length - 1, (i) => (a[i], a[i]));''',
  ),
  CollCase(
    r'''list.rotate''',
    r'''[...$1.sublist($2), ...$1.sublist(0, $2)]''',
    r'''List<int> f(List<int> a, int n) => [...a.sublist(n), ...a.sublist(0, n)];''',
    r'''a.rotate(n)''',
    r'''List<int> f(List<int> a, int n) => [...a.sublist(n), ...a.sublist(1, n)];''',
  ),
  CollCase(
    r'''iterable.splitAt''',
    r'''($1.take($2).toList(), $1.skip($2).toList())''',
    r'''(List<int>, List<int>) f(List<int> a, int n) => (a.take(n).toList(), a.skip(n).toList());''',
    r'''a.splitAt(n)''',
    r'''(List<int>, List<int>) f(List<int> a, int n, int m) => (a.take(n).toList(), a.skip(m).toList());''',
  ),
  CollCase(
    r'''iterable.zipWithIndex''',
    r'''$1.asMap().entries.map(($2) => ($2.key, $2.value))''',
    r'''Iterable<(int, int)> f(List<int> a) => a.asMap().entries.map((e) => (e.key, e.value));''',
    r'''a.zipWithIndex()''',
    r'''Iterable<(int, int)> f(List<int> a) => a.asMap().entries.map((e) => (e.value, e.key));''',
  ),
  CollCase(
    r'''iterable.mapIndexed''',
    r'''$1.asMap().entries.map(($2) => $3($2.key, $2.value))''',
    r'''Iterable<String> f(List<int> a) => a.asMap().entries.map((e) => fmt(e.key, e.value));''',
    r'''a.mapIndexed(fmt)''',
    r'''Iterable<String> f(List<int> a) => a.asMap().entries.map((e) => fmt(e.value, e.key));''',
  ),
  CollCase(
    r'''map.invert''',
    r'''Map.fromEntries($1.entries.map(($2) => MapEntry($2.value, $2.key)))''',
    r'''Map<int, String> f(Map<String, int> m) => Map.fromEntries(m.entries.map((e) => MapEntry(e.value, e.key)));''',
    r'''m.invert()''',
    r'''Map<String, int> f(Map<String, int> m) => Map.fromEntries(m.entries.map((e) => MapEntry(e.key, e.value)));''',
  ),
  CollCase(
    r'''map.mapValues''',
    r'''$1.map(($2, $3) => MapEntry($2, $A))''',
    r'''Map<String, int> f(Map<String, int> m) => m.map((k, v) => MapEntry(k, v * 2));''',
    r'''m.mapValues((v) => v * 2)''',
    r'''Map<String, int> f(Map<String, int> m) => m.map((k, v) => MapEntry(k + x, v));''',
  ),
  CollCase(
    r'''map.mapKeys''',
    r'''$1.map(($2, $3) => MapEntry($A, $3))''',
    r'''Map<String, int> f(Map<String, int> m) => m.map((k, v) => MapEntry(k.toUpperCase(), v));''',
    r'''m.mapKeys((k) => k.toUpperCase())''',
    r'''Map<String, int> f(Map<String, int> m) => m.map((k, v) => MapEntry(k, v + 1));''',
  ),
  CollCase(
    r'''map.filterKeys''',
    r'''Map.fromEntries($1.entries.where(($2) => $3($2.key)))''',
    r'''Map<String, int> f(Map<String, int> m) => Map.fromEntries(m.entries.where((e) => ok(e.key)));''',
    r'''m.filterKeys(ok)''',
    r'''Map<String, int> f(Map<String, int> m) => Map.fromEntries(m.entries.where((e) => ok(e.value)));''',
  ),
  CollCase(
    r'''map.filterValues''',
    r'''Map.fromEntries($1.entries.where(($2) => $3($2.value)))''',
    r'''Map<String, int> f(Map<String, int> m) => Map.fromEntries(m.entries.where((e) => ok(e.value)));''',
    r'''m.filterValues(ok)''',
    r'''Map<String, int> f(Map<String, int> m) => Map.fromEntries(m.entries.where((e) => ok(e.key)));''',
  ),
  CollCase(
    r'''map.filterValues''',
    r'''Map.fromEntries($1.entries.where(($2) => $2.value != null))''',
    r'''Map<String, int?> f(Map<String, int?> m) => Map.fromEntries(m.entries.where((e) => e.value != null));''',
    r'''m.filterValues((v) => v != null)''',
    r'''Map<String, int?> f(Map<String, int?> m) => Map.fromEntries(m.entries.where((e) => e.key != null));''',
  ),
  CollCase(
    r'''map.pick''',
    r'''Map.fromEntries($1.entries.where(($2) => $3.contains($2.key)))''',
    r'''Map<String, int> f(Map<String, int> m, List<String> ks) => Map.fromEntries(m.entries.where((e) => ks.contains(e.key)));''',
    r'''m.pick(ks)''',
    r'''Map<String, int> f(Map<String, int> m, List<String> ks) => Map.fromEntries(m.entries.where((e) => ks.contains(e.value)));''',
  ),
  CollCase(
    r'''map.omit''',
    r'''Map.fromEntries($1.entries.where(($2) => !$3.contains($2.key)))''',
    r'''Map<String, int> f(Map<String, int> m, List<String> ks) => Map.fromEntries(m.entries.where((e) => !ks.contains(e.key)));''',
    r'''m.omit(ks)''',
    r'''Map<String, int> f(Map<String, int> m, List<String> ks) => Map.fromEntries(m.entries.where((e) => ks.contains(e.key)));''',
  ),
  CollCase(
    r'''map.mergeAll''',
    r'''Map.fromEntries($1.expand(($2) => $2.entries))''',
    r'''Map<String, int> f(List<Map<String, int>> ms) => Map.fromEntries(ms.expand((m) => m.entries));''',
    r'''ms.mergeAll()''',
    r'''Iterable<String> f(List<Map<String, int>> ms) => ms.expand((m) => m.keys);''',
  ),
  CollCase(
    r'''map.mergeAll''',
    r'''$1.fold({}, ($2, $3) => $2..addAll($3))''',
    r'''Map<String, int> f(List<Map<String, int>> ms) => ms.fold({}, (acc, m) => acc..addAll(m));''',
    r'''ms.mergeAll()''',
    r'''Map<String, int> f(List<Map<String, int>> ms) => ms.fold({}, (acc, m) => acc..addAll(acc));''',
  ),
  CollCase(
    r'''map.toMapWith''',
    r'''Map.fromIterable($1, key: ($2) => $A, value: ($3) => $B)''',
    r'''Map<int, String> f(List<Item> a) => Map.fromIterable(a, key: (e) => e.id, value: (e) => e.name);''',
    r'''a.toMapWith((e) => e.id, (e) => e.name)''',
    r'''Map<int, Item> f(List<Item> a) => Map.fromIterable(a, key: (e) => e.id);''',
  ),
  CollCase(
    r'''map.toMapWith''',
    r'''Map.fromEntries($1.map(($2) => MapEntry($3($2), $4($2))))''',
    r'''Map<int, String> f(List<Item> a) => Map.fromEntries(a.map((e) => MapEntry(keyOf(e), valOf(e))));''',
    r'''a.toMapWith(keyOf, valOf)''',
    r'''Map<int, String> f(List<Item> a) => Map.fromEntries(a.map((e) => MapEntry(keyOf(e), valOf(e + 1))));''',
  ),
  CollCase(
    r'''map.keysList''',
    r'''$1.keys.toList()''',
    r'''List<String> f(Map<String, int> m) => m.keys.toList();''',
    r'''m.keysList''',
    r'''Set<String> f(Map<String, int> m) => m.keys.toSet();''',
  ),
  CollCase(
    r'''map.valuesList''',
    r'''$1.values.toList()''',
    r'''List<int> f(Map<String, int> m) => m.values.toList();''',
    r'''m.valuesList''',
    r'''Set<int> f(Map<String, int> m) => m.values.toSet();''',
  ),
  CollCase(
    r'''map.findKeyByValue''',
    r'''$1.entries.where(($2) => $2.value == $3).firstOrNull?.key''',
    r'''String? f(Map<String, int> m, int v) => m.entries.where((e) => e.value == v).firstOrNull?.key;''',
    r'''m.findKeyByValue(v)''',
    r'''int? f(Map<String, int> m, int v) => m.entries.where((e) => e.value == v).firstOrNull?.value;''',
  ),
  CollCase(
    r'''map.toEntriesList''',
    r'''$1.entries.map(($2) => ($2.key, $2.value)).toList()''',
    r'''List<(String, int)> f(Map<String, int> m) => m.entries.map((e) => (e.key, e.value)).toList();''',
    r'''m.toEntriesList()''',
    r'''List<(int, String)> f(Map<String, int> m) => m.entries.map((e) => (e.value, e.key)).toList();''',
  ),
  CollCase(
    r'''map.ensureKey''',
    r'''if (!$1.containsKey($2)) $1[$2] = $A;''',
    r'''void f(Map<String, int> m, String k) { if (!m.containsKey(k)) m[k] = 1; }''',
    r'''m.ensureKey(k, () => 1);''',
    r'''void f(Map<String, int> m, String k) { if (m.containsKey(k)) m[k] = 1; }''',
  ),
  CollCase(
    r'''map.ensureKey''',
    r'''if (!$1.containsKey($2)) { $1[$2] = $A; }''',
    r'''void f(Map<String, int> m, String k) { if (!m.containsKey(k)) { m[k] = 1; } }''',
    r'''m.ensureKey(k, () => 1);''',
    r'''void f(Map<String, int> m, Map<String, int> n, String k) { if (!m.containsKey(k)) { n[k] = 1; } }''',
  ),
];
