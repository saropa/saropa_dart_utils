import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/catalog/builtin_catalog.g.dart';
import 'package:saropa_scan/src/catalog/embed_gen.dart';
import 'package:test/test.dart';

void main() {
  final dir = Directory(p.join('assets', 'catalog'));

  test(
      'embedded catalog is up to date with assets/catalog (run: dart run tool/gen_embed.dart)',
      () {
    final files = catalogJsonFiles(dir);
    expect(
      kBuiltinCatalogGzB64.keys.toList(),
      files.map((f) => p.basename(f.path)).toList(),
      reason: 'file set differs; run `dart run tool/gen_embed.dart`',
    );
    for (final f in files) {
      final embedded = gzip.decode(
        base64.decode(kBuiltinCatalogGzB64[p.basename(f.path)]!),
      );
      expect(
        embedded,
        f.readAsBytesSync(),
        reason:
            '${p.basename(f.path)} changed; run `dart run tool/gen_embed.dart`',
      );
    }
  });

  test('generator output is deterministic', () {
    expect(
      generateBuiltinCatalogSource(dir),
      generateBuiltinCatalogSource(dir),
    );
  });

  test('built-in catalog has matchable rules and equals the disk catalog', () {
    final builtin = loadBuiltinCatalog();
    expect(builtin.where((e) => e.isMatchable).length, greaterThan(100));
    expect(catalogVersion(builtin), catalogVersion(loadCatalog(dir)));
  });

  test(
    'loader falls back to built-in when no directory exists; explicit dirs win',
    () async {
      final tmp = Directory.systemTemp.createTempSync('cat');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File(p.join(tmp.path, 'one.json')).writeAsStringSync(
        jsonEncode({
          'entries': [
            {
              'id': 'x.one',
              'util': 'one',
              'import': 'package:saropa_dart_utils/a.dart',
              'matcher': 'regex',
              'pattern': r'foo\(\)',
              'confidence': 0.9,
            },
          ],
        }),
      );
      final custom = await resolveCatalog(override: tmp.path);
      expect(custom.entries.map((e) => e.id), ['x.one']);
      expect(custom.origin, tmp.path);
      // Explicit but missing: no silent fallback (the caller reports the empty catalog).
      final missing = await resolveCatalog(override: p.join(tmp.path, 'nope'));
      expect(missing.isEmpty, isTrue);
      expect(missing.warnings, isNotEmpty);
    },
  );

  test(
    'empty catalog: scan exits 2 with a clear message, never a silent clean',
    () async {
      final empty = Directory.systemTemp.createTempSync('emptycat');
      final proj = Directory.systemTemp.createTempSync('proj');
      addTearDown(() {
        empty.deleteSync(recursive: true);
        proj.deleteSync(recursive: true);
      });
      File(p.join(proj.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
      final o = StringBuffer();
      final e = StringBuffer();
      final code = await runCli(
        ['scan', proj.path, '--catalog-dir', empty.path, '--no-log'],
        out: o,
        err: e,
      );
      expect(code, 2);
      expect(e.toString(), contains('no matchable rules'));
      expect(o.toString(), isEmpty);
    },
  );
}
