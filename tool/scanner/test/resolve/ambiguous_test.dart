@Tags(['slow'])
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/catalog/catalog.dart';
import 'package:saropa_scan/src/config.dart';
import 'package:saropa_scan/src/pipeline.dart';
import 'package:saropa_scan/src/resolve/syntactic_types.dart';
import 'package:saropa_scan/src/scan.dart';
import 'package:test/test.dart';

const _src = '''
List<int>? a(List<int> xs) => xs.isNotEmpty ? xs : null;
String? b(String s) => s.isNotEmpty ? s : null;
''';

void main() {
  late Directory root;
  late List<CatalogEntry> catalog;
  setUpAll(() async => catalog = loadCatalog(await defaultCatalogDir()));
  setUp(() {
    root = Directory.systemTemp.createTempSync('ambig_');
    Directory(p.join(root.path, 'lib')).createSync();
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: fx\n');
    File(p.join(root.path, 'lib', 'a.dart')).writeAsStringSync(_src);
  });
  tearDown(() => root.deleteSync(recursive: true));

  test(
      'KNOWN_ISSUES #2: String rule wins the overlap, type check rejects it, the List rule is retried',
      () async {
    final r = await runPipeline(
      ScanOptions(
        root: root.path,
        config: const ScanConfig(lowPriorityMode: 'normal'),
        useCache: false,
      ),
      catalog,
      libMatch: false,
      showAll: true,
    );
    final rules = r.findings
        .where((f) => f.range.startLine == 1)
        .map((f) => f.ruleId)
        .toList();
    expect(
      rules,
      contains('list.nullIfEmpty'),
      reason:
          'findings: ${r.findings.map((f) => '${f.range.startLine}:${f.ruleId}')}',
    );
    expect(rules, isNot(contains('string.nullIfEmpty')));
    final string =
        r.findings.where((f) => f.range.startLine == 2).map((f) => f.ruleId);
    expect(string, contains('string.nullIfEmpty'));
    final list = r.findings.firstWhere((f) => f.ruleId == 'list.nullIfEmpty');
    final rc = catalog
        .firstWhere((e) => e.id == 'list.nullIfEmpty')
        .resolvedConfidence;
    if (rc != null) expect(list.confidence, rc);
  }, timeout: const Timeout(Duration(minutes: 2)));

  group('syntactic type proofs (no SDK)', () {
    bool? verdict(String src, String needle, String expected) {
      final m = RegExp(
        '(?<![\\w.])${RegExp.escape(needle)}(?=\\.is|\\.x|\\.toString|\\)|;|\\]| *\\})',
      ).firstMatch(src);
      final off = m != null ? m.start : src.lastIndexOf(needle);
      return SyntacticTypes().receiverMatches(
        'k${src.hashCode}',
        src,
        off,
        needle.length,
        expected,
      );
    }

    test('declared parameter / local / field / literal evidence', () {
      const s = '''
class C {
  List<int> items = [];
  bool f(String p, List<int> l, dynamic d) {
    var local = '';
    final n = 3;
    return p.isEmpty && l.isEmpty && d.isEmpty && local.isEmpty && items.isEmpty && n.isEven && 'x'.isEmpty;
  }
}
''';
      expect(verdict(s, 'p', 'String'), isTrue);
      expect(verdict(s, 'l', 'String'), isFalse);
      expect(verdict(s, 'l', 'Iterable'), isTrue);
      expect(verdict(s, 'd', 'String'), isNull);
      expect(verdict(s, 'local', 'String'), isTrue);
      expect(verdict(s, 'items', 'List'), isTrue);
      expect(verdict(s, 'n', 'num'), isTrue);
      expect(verdict("var q = 'x'.isEmpty;", "'x'", 'String'), isTrue);
    });

    test('well-known calls; user classes stay unknown', () {
      const s =
          'class Box {}\nvoid f(Box b, Object o) { b.toString().isEmpty; o.toString(); [1].isEmpty; b.x; }';
      expect(verdict(s, 'b.toString()', 'String'), isTrue);
      expect(verdict(s, '[1]', 'String'), isFalse);
      expect(verdict(s, 'b', 'String'), isNull);
    });
  });
}
