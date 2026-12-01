import 'dart:io';

import 'package:saropa_scan/src/clones/clones.dart';
import 'package:test/test.dart';

/// Variant [v] of a long function: the first [v] statements call `alt$j`
/// instead of `op$j`, so neighbours are near-misses (one statement apart)
/// while distant variants drift far apart (a transitive chain).
String _chainFn(String name, int v, int stmts, {bool doc = false}) {
  final sb = StringBuffer();
  if (doc) sb.writeln('/// Doc comment for $name.');
  sb.writeln('int $name(List<int> xs) {');
  for (var j = 0; j < stmts; j++) {
    final n = j < v ? 'alt$j' : 'op$j';
    sb.writeln('  final a$j = xs.$n(xs.length) + $j;');
    sb.writeln('  if (a$j > xs.first) { xs.sink$j(a$j); }');
  }
  sb.writeln('  return xs.length;');
  sb.writeln('}');
  return sb.toString();
}

Directory _corpus(int variants, {int stmts = 80, bool doc = false}) {
  final d = Directory.systemTemp.createTempSync('chain');
  for (var v = 0; v < variants; v++) {
    File('${d.path}/f$v.dart')
        .writeAsStringSync(_chainFn('fn$v', v, stmts, doc: doc));
  }
  return d;
}

double _jaccard(Set<int> a, Set<int> b) {
  final shared = a.intersection(b).length;
  return shared / (a.length + b.length - shared);
}

void main() {
  group('near-miss clustering does not chain', () {
    test('every member pair of a near-miss cluster meets the threshold',
        () async {
      final d = _corpus(60);
      addTearDown(() => d.deleteSync(recursive: true));
      const sim = 0.9;
      final (clusters, units) = await CloneRunner(jobs: 1)
          .detectClusters(root: d.path, minStatements: 6, similarity: sim);
      final fps = <String, Set<int>>{};
      for (final u in units.values) {
        for (final b in u.blocks.where((b) => b.kind == BlockKind.function)) {
          fps[u.path] =
              winnow(sliceTokens(u.tokens, b.tokStart, b.tokEnd, struct: true));
        }
      }
      final near = clusters.where((c) => c.nearMiss).toList();
      expect(near, isNotEmpty);
      for (final c in near) {
        expect(c.occurrences, lessThan(60)); // never one chained mega-cluster
        for (final x in c.blocks) {
          for (final y in c.blocks) {
            if (identical(x, y)) continue;
            expect(_jaccard(fps[x.file]!, fps[y.file]!),
                greaterThanOrEqualTo(sim),
                reason: '${x.file} vs ${y.file} in ${c.id}');
          }
        }
      }
    });

    test('cluster size is capped (diameter bound)', () async {
      final d = Directory.systemTemp.createTempSync('cap');
      addTearDown(() => d.deleteSync(recursive: true));
      // 90 identical-ish near copies (differ by one literal-free tweak).
      for (var i = 0; i < 90; i++) {
        File('${d.path}/g$i.dart').writeAsStringSync(_chainFn('g$i', 0, 30)
            .replaceFirst('xs.op29(', 'xs.tweak${i % 2}('));
      }
      final (clusters, _) = await CloneRunner(jobs: 1)
          .detectClusters(root: d.path, minStatements: 6, similarity: 0.8);
      for (final c in clusters.where((c) => c.nearMiss)) {
        expect(c.occurrences, lessThanOrEqualTo(60));
      }
    });

    test('spans are non-degenerate and exclude doc comments', () async {
      final d = _corpus(6, stmts: 40, doc: true);
      addTearDown(() => d.deleteSync(recursive: true));
      final (clusters, units) = await CloneRunner(jobs: 1)
          .detectClusters(root: d.path, minStatements: 6, similarity: 0.7);
      expect(clusters, isNotEmpty);
      for (final c in clusters) {
        for (final b in c.blocks) {
          final text = units[b.file]!.source.substring(b.offset, b.end).trim();
          expect(text, isNotEmpty);
          expect(text.startsWith('///'), isFalse, reason: text);
          expect(RegExp(r'^[)}\];,]').hasMatch(text), isFalse, reason: text);
        }
      }
    });
  });

  group('boilerplate filtering', () {
    test('short idiom repeated in many files is not reported', () async {
      final d = Directory.systemTemp.createTempSync('boiler');
      addTearDown(() => d.deleteSync(recursive: true));
      for (var i = 0; i < 40; i++) {
        File('${d.path}/fix$i.dart').writeAsStringSync('''
void run$i(dynamic builder, dynamic target, dynamic replacement) {
  builder.addSimpleReplacement(SourceRange(target.offset, target.length), replacement);
  builder.finish();
}
''');
      }
      final f = await CloneRunner(jobs: 1).run(root: d.path, minStatements: 4);
      final big = f.where((m) => (m['cluster'] as Map)['occurrences'] >= 25);
      expect(big, isEmpty);
    });

    test('field-assigning constructors and trivial accessors are ignored',
        () async {
      final d = Directory.systemTemp.createTempSync('ctor');
      addTearDown(() => d.deleteSync(recursive: true));
      for (var i = 0; i < 4; i++) {
        File('${d.path}/c$i.dart').writeAsStringSync('''
class C$i {
  C$i(int a, int b, int c, int d, int e, int f) {
    this.a = a; this.b = b; this.c = c; this.d = d; this.e = e; this.f = f;
  }
  int a = 0, b = 0, c = 0, d = 0, e = 0, f = 0;
}
''');
      }
      final f = await CloneRunner(jobs: 1).run(root: d.path, minStatements: 4);
      expect(f, isEmpty);
    });

    test('low-entropy repeated statements are not candidates', () async {
      final d = Directory.systemTemp.createTempSync('entropy');
      addTearDown(() => d.deleteSync(recursive: true));
      for (var i = 0; i < 4; i++) {
        File('${d.path}/e$i.dart').writeAsStringSync('''
void e$i(List<int> x) {
  x.clear(); x.clear(); x.clear(); x.clear(); x.clear(); x.clear(); x.clear();
}
''');
      }
      final f = await CloneRunner(jobs: 1).run(root: d.path, minStatements: 6);
      expect(f, isEmpty);
    });
  });
}
