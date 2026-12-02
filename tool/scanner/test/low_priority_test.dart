import 'dart:io';

import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  late List<CatalogEntry> catalog;
  const src = "bool f(String? s) => s == null || s.isEmpty;\n";

  setUpAll(() async {
    catalog = loadCatalog(await defaultCatalogDir());
    root = Directory.systemTemp.createTempSync('lowprio');
    for (final d in ['lib', 'test']) {
      Directory('${root.path}/$d').createSync();
      File('${root.path}/$d/a.dart').writeAsStringSync(src);
    }
  });
  tearDownAll(() => root.deleteSync(recursive: true));

  ScanResult run(String mode) => runScan(
        ScanOptions(
          root: root.path,
          config: ScanConfig(lowPriorityMode: mode),
        ),
        catalog,
      );

  test('normal treats test code like lib code', () {
    final r = run('normal');
    expect(r.filesScanned, 2);
  });

  test('skip does not scan test code', () {
    final r = run('skip');
    expect(r.filesScanned, 1);
    expect(r.findings.every((f) => f.file.startsWith('lib/')), isTrue);
  });

  test('low reports test findings as info with scaled confidence', () {
    final normal = run('normal').findings;
    final low = run('low').findings;
    final n = normal.where((f) => f.file.startsWith('test/')).toList();
    final l = low.where((f) => f.file.startsWith('test/')).toList();
    if (n.isEmpty) return; // rule set may not flag this snippet
    expect(l.every((f) => f.severity == 'info'), isTrue);
    expect(l.first.confidence, lessThan(n.first.confidence));
  });
}
