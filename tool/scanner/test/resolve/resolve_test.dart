@Tags(['slow'])
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/catalog/catalog.dart';
import 'package:saropa_scan/src/models.dart';
import 'package:saropa_scan/src/resolve/resolve.dart';
import 'package:test/test.dart';

const _src = '''
class Box { bool get isEmpty => true; }
extension type Id(String s) { bool get isEmpty => s.isEmpty; }
extension type Name(String s) implements String {}
bool a(String s) => s.isEmpty;
bool b(Box x) => x.isEmpty;
bool c(String? s) => s!.isEmpty;
bool d(Id i) => i.isEmpty;
bool e(dynamic x) => x.isEmpty;
bool f(Name n) => n.isEmpty;
bool g(List<int> l) => l.isEmpty;
bool h(String? s) => s?.isEmpty ?? true;
''';

void main() {
  late Directory dir;
  late List<String> lines;
  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('resolve_fx');
    File(p.join(dir.path, 'pubspec.yaml'))
        .writeAsStringSync('name: fx\nenvironment:\n  sdk: ">=3.5.0 <4.0.0"\n');
    Directory(p.join(dir.path, '.dart_tool')).createSync();
    File(p.join(dir.path, '.dart_tool', 'package_config.json'))
        .writeAsStringSync(
      '{"configVersion":2,"packages":[{"name":"fx","rootUri":"../","packageUri":"lib/","languageVersion":"3.5"}]}',
    );
    Directory(p.join(dir.path, 'lib')).createSync();
    File(p.join(dir.path, 'lib', 'a.dart')).writeAsStringSync(_src);
    lines = _src.split('\n');
  });
  tearDownAll(() => dir.deleteSync(recursive: true));

  Finding finding(int line, String needle, {String safety = 'safe'}) {
    final col = lines[line - 1].indexOf(needle) + 1;
    final r = Range(
      startLine: line,
      startCol: col,
      endLine: line,
      endCol: col + needle.length,
    );
    return Finding(
      kind: 'replaceable',
      ruleId: 'string.isEmpty',
      file: 'lib/a.dart',
      range: r,
      severity: 'info',
      message: 'm',
      confidence: 0.8,
      fix: Fix(safety: safety, edits: const <Edit>[]),
    );
  }

  const cat = [
    CatalogEntry(
      id: 'string.isEmpty',
      util: 'u',
      import: '',
      receiverType: 'String?',
    ),
  ];

  test('verdicts per receiver kind', () async {
    final v = TypeVerifier(dir.path);
    Future<bool?> m(int line, String needle) {
      final f = finding(line, needle);
      final off =
          lines.take(line - 1).fold<int>(0, (a, l) => a + l.length + 1) +
              f.range.startCol -
              1;
      return v.receiverMatches('lib/a.dart', off, needle.length, 'String?');
    }

    expect(await m(4, 's.isEmpty'), isTrue); // String
    expect(await m(5, 'x.isEmpty'), isFalse); // custom class
    expect(await m(6, 's!.isEmpty'), isTrue); // nullable promoted
    expect(await m(7, 'i.isEmpty'), isFalse); // extension type, not String
    expect(await m(8, 'x.isEmpty'), isNull); // dynamic
    expect(await m(9, 'n.isEmpty'), isTrue); // extension type implements String
    expect(await m(10, 'l.isEmpty'), isFalse);
    expect(await m(11, 's?.isEmpty'), isTrue); // nullable receiver
    expect(v.warnings, isEmpty);
    await v.dispose();
  });

  test('verifyFindings drops, upgrades, downgrades', () async {
    final fs = [
      finding(4, 's.isEmpty'),
      finding(5, 'x.isEmpty'),
      finding(8, 'x.isEmpty'),
    ];
    final out = await verifyFindings(fs, dir.path, catalog: cat);
    expect(out.length, 2);
    expect(out[0].confidence, closeTo(0.85, 1e-9));
    expect(out[0].fix!.safety, 'safe');
    expect(out[1].fix!.safety, 'review');
    expect(out[1].confidence, 0.8);
  });

  test('rules without receiverType pass through', () async {
    final f = finding(5, 'x.isEmpty');
    final out = await verifyFindings(
      [f],
      dir.path,
      catalog: const [CatalogEntry(id: 'string.isEmpty', util: '', import: '')],
    );
    expect(out.single, same(f));
  });

  test('missing package config warns but still resolves core types', () async {
    final d = Directory.systemTemp.createTempSync('resolve_nopub');
    Directory(p.join(d.path, 'lib')).createSync();
    File(p.join(d.path, 'pubspec.yaml'))
        .writeAsStringSync('name: np\nenvironment:\n  sdk: ">=3.5.0 <4.0.0"\n');
    File(p.join(d.path, 'lib', 'a.dart')).writeAsStringSync(_src);
    final warns = <String>[];
    final out = await verifyFindings(
      [finding(5, 'x.isEmpty'), finding(4, 's.isEmpty')],
      d.path,
      catalog: cat,
      onWarning: warns.add,
    );
    expect(warns.any((w) => w.contains('dart pub get')), isTrue);
    expect(out.length, 1);
    d.deleteSync(recursive: true);
  });
}
