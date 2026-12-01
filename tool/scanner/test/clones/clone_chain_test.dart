import 'dart:io';

import 'package:saropa_scan/src/clones/clones.dart';
import 'package:test/test.dart';

/// A function whose body is a sliding window over a long sequence of
/// structurally distinct statements, so neighbours (shift by [shift]) are
/// near-misses while distant variants share nothing.
String _chainFn(String name, int variant,
    {int window = 30, int shift = 3, bool doc = false}) {
  final sb = StringBuffer();
  if (doc) sb.writeln('/// Doc comment for $name.');
  sb.writeln('int $name(List<int> xs) {');
  for (var j = variant * shift; j < variant * shift + window; j++) {
    sb.writeln('  final a$j = xs.op$j(xs.length) + $j;');
    sb.writeln('  if (a$j > xs.first) { xs.sink$j(a$j); }');
  }
  sb.writeln('  return xs.length;');
  sb.writeln('}');
  return sb.toString();
}

Directory _corpus(int variants, {bool doc = false}) {
  final d = Directory.systemTemp.createTempSync('chain');
  for (var v = 0; v < variants; v++) {
    File('${d.path}/f$v.dart').writeAsStringSync(
        _chainFn('fn$v', v, doc: doc));
  }
  return d;
}

void main() {
  group('near-miss clustering does not chain', () {
    test('sliding-window variants split into bounded complete-linkage groups',
        () async {
      final d = _corpus(14);
      addTearDown(() => d.deleteSync(recursive: true));
      const sim = 0.8;
      final (clusters, units) = await CloneRunner(jobs: 1)
          .detectClusters(root: d.path, minStatements: 6, similarity: sim);
      final near = clusters.where((c) => c.nearMiss).toList();
      expect(near, isNotEmpty);
      // 14 variants chained via adjacent overlap would be one 14-member
      // cluster under single linkage.
      for (final c in near) {
        expect(c.occurrences, lessThan(14));
        // Every member pair must itself meet the threshold (complete
        // linkage): first/last variants in a cluster still overlap enough.
        final ids = c.blocks
            .map((b) => int.parse(RegExp(r'f(\d+)').firstMatch(b.file)![1]!))
            .toList()
          ..sort();
        final spanVariants = ids.last - ids.first;
        // Overlap of window 30 shifted by 3*span statements is
        // (30 - 3*span)/(30 + 3*span); must stay >= threshold.
        final overlap = (30 - 3 * spanVariants) / (30 + 3 * spanVariants);
        expect(overlap, greaterThanOrEqualTo(sim - 0.15),
            reason: 'cluster spans variants $ids');
      }
      expect(units, isNotEmpty);
    });

    test('spans are non-degenerate and exclude doc comments', () async {
      final d = _corpus(6, doc: true);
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
      final f = await CloneRunner(jobs: 1).run(root: d.path, minStatements: 2);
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
