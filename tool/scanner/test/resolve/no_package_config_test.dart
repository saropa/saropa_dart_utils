@Tags(['slow'])
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/catalog/catalog.dart';
import 'package:saropa_scan/src/config.dart';
import 'package:saropa_scan/src/pipeline.dart';
import 'package:saropa_scan/src/resolve/type_verifier.dart';
import 'package:saropa_scan/src/scan.dart';
import 'package:test/test.dart';

/// Projects without `dart pub get` (no .dart_tool/package_config.json) must still
/// resolve core types through an in-memory synthetic package config.
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('nopubget_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Directory copyDemoNoDartTool() {
    final dest = Directory(p.join(tmp.path, 'demo'))..createSync();
    for (final f in Directory(
      'demo',
    ).listSync(recursive: true).whereType<File>()) {
      final rel = p.relative(f.path, from: 'demo');
      if (rel.startsWith('.dart_tool') || rel.startsWith('.saropa_scan'))
        continue;
      File(p.join(dest.path, rel))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(f.readAsBytesSync());
    }
    return dest;
  }

  test(
      'core types resolve without a package config; nothing is written to the project',
      () async {
    final root = Directory(p.join(tmp.path, 'fx'))..createSync();
    Directory(p.join(root.path, 'lib')).createSync();
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: fx\n');
    const src =
        'bool a(String s) => s.isEmpty;\nbool g(List<int> l) => l.isEmpty;\n';
    final file = p.join(root.path, 'lib', 'a.dart')..toString();
    File(file).writeAsStringSync(src);
    final v = TypeVerifier(root.path);
    expect(
      await v.expressionMatches(file, src.indexOf('s.isEmpty'), 1, 'String'),
      isTrue,
    );
    expect(
      await v.expressionMatches(file, src.indexOf('l.isEmpty'), 1, 'String'),
      isFalse,
    );
    expect(
      await v.expressionMatches(file, src.indexOf('l.isEmpty'), 1, 'Iterable'),
      isTrue,
    );
    expect(v.warnings.join(), isNot(contains('Unable to find the context')));
    await v.dispose();
    expect(Directory(p.join(root.path, '.dart_tool')).existsSync(), isFalse);
  });

  test(
    'scan auto-resolve works on the demo copied without .dart_tool',
    () async {
      final d = copyDemoNoDartTool();
      expect(Directory(p.join(d.path, '.dart_tool')).existsSync(), isFalse);
      final catalog = loadCatalog(await defaultCatalogDir());
      final res = await runPipeline(
        ScanOptions(root: d.path, config: const ScanConfig(), useCache: false),
        catalog,
        libMatch: false,
        showAll: true,
      );
      final stats = res.resolveStats!;
      expect(
        stats.confirmed + stats.dropped,
        greaterThan(0),
        reason: 'core types must resolve',
      );
      expect(
        res.warnings.join('\n'),
        isNot(contains('Unable to find the context')),
      );
      expect(res.warnings.join('\n'), isNot(contains('Could not resolve')));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
