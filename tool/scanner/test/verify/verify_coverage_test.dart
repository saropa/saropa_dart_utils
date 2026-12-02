@Tags(['slow', 'exec'])
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/catalog/catalog.dart';
import 'package:saropa_scan/src/verify/samples.dart';
import 'package:saropa_scan/src/verify/signatures.dart';
import 'package:saropa_scan/src/verify/verify.dart';
import 'package:test/test.dart';

CatalogEntry entry(
  String id,
  String pattern,
  String replacement,
  String recv, {
  String safety = 'safe',
  String import = 'package:saropa_dart_utils/u.dart',
}) =>
    CatalogEntry(
      id: id,
      util: id,
      import: import,
      pattern: pattern,
      replacement: replacement,
      receiverType: recv,
      safety: safety,
      matcher: 'tokens',
    );

void main() {
  group('collection samplers', () {
    test('List<int>? has null, empty, single, duplicates and a large case', () {
      final List<String> s = samplesFor('List<int>?')!;
      expect(s, contains('null'));
      expect(s, contains('<int>[]'));
      expect(
        s.any((String x) => RegExp(r'^<int>\[[^,]+\]$').hasMatch(x)),
        isTrue,
      );
      expect(s.any((String x) => x == '<int>[2, 2]'), isTrue);
      expect(s.any((String x) => x.contains('generate(40')), isTrue);
    });

    test('nullable elements include null elements', () {
      final List<String> s = samplesFor('List<int?>')!;
      expect(s, contains('<int?>[null]'));
      expect(s.any((String x) => x.contains('null, 2')), isTrue);
    });

    test('Iterable receivers mix lists, sets and lazy iterables', () {
      final List<String> s = samplesFor('Iterable<String>')!;
      expect(s.any((String x) => x.contains('.map(')), isTrue);
      expect(s.any((String x) => x.startsWith('<String>{')), isTrue);
    });

    test('Set, Map, Duration, Object?, Uri and function types', () {
      expect(samplesFor('Set<int>'), isNotEmpty);
      expect(
        samplesFor('Map<String, int?>')!.any((String x) => x.contains('null')),
        isTrue,
      );
      expect(samplesFor('Duration')!, contains('Duration.zero'));
      expect(samplesFor('Object?')!, contains('null'));
      expect(samplesFor('Uri'), isNotEmpty);
      expect(samplesFor('bool Function(int)')!.first, startsWith('(int e) =>'));
      expect(
        samplesFor('int? Function(String)')!
            .any((String x) => x.contains('null')),
        isTrue,
      );
      expect(samplesFor('num Function(int)'), isNotEmpty);
      expect(samplesFor('Widget'), isNull);
    });

    test('raw receiver names resolve', () {
      expect(concreteType('List'), 'List<int>');
      expect(concreteType('Iterable'), 'List<int>');
      expect(concreteType('Map'), 'Map<String, int>');
      expect(concreteType('Duration'), 'Duration');
    });
  });

  group('signature-driven typing and extraction (fake util package)', () {
    late Directory root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('saropa_cov_test_');
      File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync(
        'name: saropa_dart_utils\nenvironment:\n  sdk: ">=3.0.0 <4.0.0"\n',
      );
      Directory(p.join(root.path, 'lib')).createSync();
      File(p.join(root.path, 'lib', 'u.dart')).writeAsStringSync('''
typedef Pred<T> = bool Function(T e);
extension S on String {
  String removePrefix(String prefix) => startsWith(prefix) ? substring(prefix.length) : this;
}
extension D on DateTime {
  bool within(int days, DateTime now) => !isBefore(DateTime(now.year, now.month, now.day - days)) && !isAfter(now);
}
extension I<T> on Iterable<T> {
  bool none(Pred<T> test) => !any(test);
  bool constant() => true;
}
extension EN<T extends Enum> on Iterable<T> {
  T? byNameTry(String name) {
    for (final T v in this) {
      if (v.name == name) return v;
    }
    return null;
  }
}
extension M<K, V> on Map<K, V> {
  List<K> keysList() => keys.toList();
}
''');
      File(p.join(root.path, 'lib', 'fl.dart')).writeAsStringSync('''
import 'package:flutter/widgets.dart';
import 'package:saropa_dart_utils/dep.dart';
part 'fl_part.dart';
extension F on String {
  String viaDep() => depTrim(this);
  String viaPart() => partTrim();
  Widget w() => throw 1;
}
''');
      File(p.join(root.path, 'lib', 'fl_part.dart')).writeAsStringSync(
        "part of 'fl.dart';\nextension P on String { String partTrim() => trim(); }\n",
      );
      File(p.join(root.path, 'lib', 'dep.dart')).writeAsStringSync(
        "import 'package:flutter/widgets.dart';\nString depTrim(String s) => s.trim();\nWidget bad() => throw 1;\n",
      );
    });
    tearDown(() => root.deleteSync(recursive: true));

    test('argument types come from the real signature, not a guess', () {
      final SigIndex sigs = SigIndex(root.path, 'saropa_dart_utils')
        ..filesDeclaring('');
      final Synthesis rp = synthesise(
        entry(
          's.rp',
          r'$1.startsWith($2) ? $1.substring($2.length) : $1',
          r'$1.removePrefix($2)',
          'String',
        ),
        sigs: sigs,
      ).synthesis!;
      expect(
        <String, String>{for (final HoleSpec h in rp.params) h.key: h.type},
        <String, String>{'1': 'String', '2': 'String'},
      );
      final Synthesis w = synthesise(
        entry(
          'd.w',
          r'!$1.isBefore(DateTime($2.year, $2.month, $2.day - $3)) && !$1.isAfter($2)',
          r'$1.within($3, $2)',
          'DateTime',
        ),
        sigs: sigs,
      ).synthesis!;
      expect(
        <String, String>{for (final HoleSpec h in w.params) h.key: h.type},
        <String, String>{'1': 'DateTime', '2': 'DateTime', '3': 'int'},
      );
      final Synthesis n = synthesise(
        entry('i.none', r'$1.where($A).isEmpty', r'$1.none($A)', 'Iterable'),
        sigs: sigs,
      ).synthesis!;
      expect(
        n.params.firstWhere((HoleSpec h) => h.key == 'A').type,
        'bool Function(int)',
      );
      expect(
        n.params.firstWhere((HoleSpec h) => h.key == '1').type,
        'Iterable<int>',
      );
    });

    test(
        'end to end: typed, extracted (part inlined, dep pruned), vacuous and broken',
        () async {
      final List<CatalogEntry> es = <CatalogEntry>[
        entry(
          's.rp',
          r'$1.startsWith($2) ? $1.substring($2.length) : $1',
          r'$1.removePrefix($2)',
          'String',
        ),
        entry('i.none', r'$1.where($A).isEmpty', r'$1.none($A)', 'Iterable'),
        entry(
          'i.nonebad',
          r'$1.where($A).isNotEmpty',
          r'$1.none($A)',
          'Iterable',
        ),
        entry(
          'e.by',
          r'$1.values.where((e) => e.name == $2).firstOrNull',
          r'$1.values.byNameTry($2)',
          '',
        ),
        entry('m.keys', r'$1.keys.toList()', r'$1.keysList()', 'Map'),
        entry(
          'x.nd',
          r'DateTime.now().microsecondsSinceEpoch + $1',
          r'$1.hashCode',
          'int',
        ),
        entry('i.vacuous', r'true', r'$1.constant()', 'Iterable'),
        entry(
          'f.dep',
          r'$1.trim()',
          r'$1.viaDep()',
          'String',
          import: 'package:saropa_dart_utils/fl.dart',
        ),
        entry(
          'f.part',
          r'$1.trim()',
          r'$1.viaPart()',
          'String',
          import: 'package:saropa_dart_utils/fl.dart',
        ),
        entry(
          'f.widget',
          r'$1.trim()',
          r'$1.w()',
          'String',
          import: 'package:saropa_dart_utils/fl.dart',
        ),
      ];
      final VerificationReport rep = await verifyEntries(
        es,
        repoRoot: root.path,
        fetchPackages: false,
        batchSize: 20,
        allowExec: true,
      );
      final Map<String, String> st = <String, String>{
        for (final VerifyOutcome o in rep.outcomes) o.ruleId: o.status,
      };
      final String why = rep.outcomes
          .map(
            (VerifyOutcome o) => '${o.ruleId}: ${o.status} ${o.reason ?? ''}',
          )
          .join('\n');
      expect(st['s.rp'], 'verified', reason: why);
      expect(st['i.none'], 'verified');
      expect(st['i.nonebad'], 'diverged');
      expect(st['m.keys'], 'verified', reason: why);
      expect(st['i.vacuous'], 'unverifiable'); // no holes / constant
      expect(st['e.by'], 'verified', reason: why);
      expect(st['x.nd'], 'unverifiable', reason: why);
      expect(st['f.dep'], 'verified-extracted');
      expect(st['f.part'], 'verified-extracted');
      expect(st['f.widget'], 'unverifiable');
    });
  });
}
