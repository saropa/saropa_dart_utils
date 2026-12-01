import 'dart:io';

import 'package:saropa_scan/src/clones/au/au.dart';
import 'package:saropa_scan/src/clones/clones.dart';
import 'package:test/test.dart';

String get _fixtures {
  final fromScript = Platform.script
      .resolve('../../fixtures/clones')
      .toFilePath();
  for (final c in <String>[
    fromScript,
    'test/fixtures/clones',
    'tool/scanner/test/fixtures/clones',
  ]) {
    if (Directory(c).existsSync()) return c;
  }
  throw StateError('fixtures not found from ${Directory.current.path}');
}

void main() {
  group('findings carry the richer suggestion (backward compatible)', () {
    test('legacy fields kept, AU fields added', () async {
      final f = await CloneRunner(jobs: 1).run(root: '$_fixtures/type12');
      expect(f, hasLength(3));
      for (final m in f) {
        final c = m['cluster'] as Map;
        final s = c['suggestion'] as Map;
        expect(
          s.keys,
          containsAll(<String>[
            'name',
            'signature',
            'body',
            'parameters',
            'extensionForm',
            'note', // legacy
            'tier', 'refusals', 'holes', 'proposal', 'score', // new
          ]),
        );
        final prop = s['proposal'] as Map;
        expect(prop['params'], isNotEmpty);
        expect(prop['callSites'], hasLength(3));
        expect((s['holes'] as List).first, containsPair('kind', 'literal'));
        expect(c['callSite'], isA<String>());
      }
    });

    test('proposeForCluster parses statement runs with file offsets', () async {
      final (clusters, _) = await CloneRunner(jobs: 1)
          .detectClusters(root: '$_fixtures/type12');
      final cluster = clusters.single;
      final units = <String, FileUnit>{};
      for (final b in cluster.blocks) {
        final path = '$_fixtures/type12/${b.file}';
        units[b.file] = extractFile(
          b.file,
          File(path).readAsStringSync(),
          minStatements: 2,
        )!;
      }
      final p = proposeForCluster(cluster, units);
      expect(p, isNotNull);
      expect(p!.callSites, hasLength(cluster.occurrences));
      for (var i = 0; i < cluster.blocks.length; i++) {
        final b = cluster.blocks[i];
        final site = p.callSites[i];
        // The call site replaces the function body in file coordinates.
        expect(site.start, greaterThanOrEqualTo(b.offset));
        expect(site.end, b.end);
      }
    });
  });
}
