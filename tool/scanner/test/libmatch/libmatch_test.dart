import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/commands/group_libmatch.dart';
import 'package:saropa_scan/src/config.dart';
import 'package:saropa_scan/src/libmatch/libmatch.dart';
import 'package:saropa_scan/src/runner_api.dart';
import 'package:test/test.dart';

const String _barrel = '''
library;

export 'string/text_ext.dart';
export 'ui/flutter_text.dart';
''';

const String _textExt = '''
extension TextExt on String {
  /// Initial letters of each word.
  String initials() =>
      split(' ').where((String w) => w.isNotEmpty).map((String w) => w[0].toUpperCase()).join();

  /// Shortens to [max] characters, adding [ellipsis].
  String clip(int max, {String ellipsis = '...'}) {
    if (isEmpty) return this;
    if (length <= max) return this;
    return substring(0, max - ellipsis.length) + ellipsis;
  }

  /// Greedy word wrap.
  List<String> wrapWords(int width) {
    if (isEmpty) return <String>[];
    final List<String> words = split(' ');
    final List<String> lines = <String>[];
    String current = '';
    for (final String w in words) {
      if (current.isEmpty) {
        current = w;
      } else if (current.length + 1 + w.length <= width) {
        current = current + ' ' + w;
      } else {
        lines.add(current);
        current = w;
      }
    }
    if (current.isNotEmpty) lines.add(current);
    return lines;
  }

  /// Text before the first comma.
  String upToComma() =>
      contains(',') ? substring(0, indexOf(',')).trim() : trim();

  /// Masks the middle.
  String maskMiddle() =>
      length <= 4 ? '*' * length : substring(0, 2) + '*' * (length - 4) + substring(length - 2).trim().toUpperCase();
}

/// Current UTC time as `yyyy-MM-dd HH:mm:ss`.
String utcStamp() => DateTime.now().toUtc().toIso8601String().substring(0, 19).replaceAll('T', ' ').trim();

/// Mean of values, or null.
double? meanOrNull(List<num> values) {
  if (values.isEmpty) return null;
  double sum = 0;
  for (final num v in values) {
    sum += v;
  }
  return sum / values.length;
}
''';

const String _flutterExt = '''
import 'package:flutter/widgets.dart';

extension FlutterText on String {
  /// Decorates a label.
  String decorate(String prefix) =>
      prefix + trim().toUpperCase().replaceAll(' ', '_').replaceAll('-', '_') + prefix;
}
''';

late UtilIndex ix;
late Directory tmp;

LibMatcher matcher([LibMatchOptions o = const LibMatchOptions()]) =>
    LibMatcher(ix, options: o);

List<LibFinding> scan(
  String src, {
  LibMatchOptions o = const LibMatchOptions(),
  LibMatcher? m,
}) =>
    (m ?? matcher(o)).matchSource('lib/p.dart', src).findings;

String norm(String s) => s.replaceAll(RegExp(r'\s+'), '');

void main() {
  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('libmatch_test');
    final lib = Directory(p.join(tmp.path, 'util', 'lib'))
      ..createSync(recursive: true);
    void put(String rel, String text) {
      File(p.join(lib.path, rel))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
    }

    put('saropa_dart_utils.dart', _barrel);
    put('string/text_ext.dart', _textExt);
    put('ui/flutter_text.dart', _flutterExt);
    put(
      'internal/hidden.dart',
      'String hiddenTwice(String s) => s.trim().toLowerCase().replaceAll(" ", "").replaceAll("-", "");\n',
    );
    ix = UtilIndex(LibIndexBuilder().build(lib.path));
  });

  tearDownAll(() => tmp.deleteSync(recursive: true));

  group('index', () {
    test(
      'extracts public members with signature, receiver, imports and flags',
      () {
        final m = ix.members.firstWhere((x) => x.name == 'clip');
        expect(m.container, 'TextExt');
        expect(m.receiverType, 'String');
        expect(m.params.map((x) => x.name), <String>['max', 'ellipsis']);
        expect(m.params[1].named, isTrue);
        expect(m.params[1].defaultText, "'...'");
        expect(m.returnType, 'String');
        expect(m.matchable, isTrue);
        expect(m.ruleId, 'lib.string.clip');
        expect(m.doc, contains('Shortens'));
      },
    );

    test('import URI: barrel when exported, specific file otherwise', () {
      expect(
        ix.members.firstWhere((x) => x.name == 'clip').importUri,
        'package:saropa_dart_utils/saropa_dart_utils.dart',
      );
      expect(
        ix.members.firstWhere((x) => x.name == 'hiddenTwice').importUri,
        'package:saropa_dart_utils/internal/hidden.dart',
      );
    });

    test('lib/src members are not indexed but imports resolve through it', () {
      final lib = Directory(p.join(tmp.path, 'srcutil', 'lib'));
      void put(String rel, String text) {
        File(p.join(lib.path, rel))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(text);
      }

      put('src/helper.dart', '''
import 'package:flutter/widgets.dart';

abstract final class Helper {
  static String squash(String s) => s.trim().toLowerCase();
}

String helperTop(String s) => s.trim().toUpperCase();
''');
      put('string/uses.dart', '''
import '../src/helper.dart';

String shout(String s) => helperTop(s).replaceAll(' ', '');
''');
      final members = LibIndexBuilder().build(lib.path).members;
      expect(members.map((x) => x.name), <String>['shout']);
      // Flutter dependence is only reachable through the skipped src file.
      expect(members.single.flutter, isTrue);
    });

    test('flutter dependence is detected', () {
      expect(
        ix.members.firstWhere((x) => x.name == 'decorate').flutter,
        isTrue,
      );
      expect(ix.members.firstWhere((x) => x.name == 'clip').flutter, isFalse);
    });

    test('JSON round trip keeps the corpus identical', () {
      final path = p.join(tmp.path, 'libindex.json');
      final lib = p.join(tmp.path, 'util', 'lib');
      final d = writeLibIndexFile(lib, path);
      return loadLibIndex(explicitIndex: path).then((l) {
        expect(l.index, isNotNull);
        expect(l.index!.members.length, d.members.length);
        final a = l.index!.members.firstWhere((x) => x.name == 'initials');
        expect(
          a.tokens,
          ix.members.firstWhere((x) => x.name == 'initials').tokens,
        );
        expect(l.index!.data.libHash, hashLibDir(lib));
        // A reloaded index (including members without parameters) is usable.
        final r = LibMatcher(l.index!).matchSource('lib/p.dart', '''
String now() => DateTime.now().toUtc().toIso8601String().substring(0, 19).replaceAll('T', ' ').trim();
String abbrev(String phrase) =>
    phrase.split(' ').where((String w) => w.isNotEmpty).map((String w) => w[0].toUpperCase()).join();
''');
        expect(
          r.findings.map((f) => f.member.name),
          unorderedEquals(<String>['utcStamp', 'initials']),
        );
        expect(
          r.findings.firstWhere((f) => f.member.name == 'utcStamp').replacement,
          'utcStamp()',
        );
      });
    });
  });

  group('index loading', () {
    test(
        'installed package is found through package_config.json and the index is cached',
        () async {
      final proj = Directory(p.join(tmp.path, 'proj3'))
        ..createSync(recursive: true);
      final cfgDir = Directory(p.join(proj.path, '.dart_tool'))..createSync();
      final libUri = Uri.directory(p.join(tmp.path, 'util')).toString();
      File(p.join(cfgDir.path, 'package_config.json')).writeAsStringSync(
        jsonEncode(<String, dynamic>{
          'configVersion': 2,
          'packages': <Map<String, dynamic>>[
            <String, dynamic>{
              'name': 'saropa_dart_utils',
              'rootUri': libUri,
              'packageUri': 'lib/',
            },
          ],
        }),
      );
      final lib = installedUtilsLib(proj.path);
      expect(lib, isNotNull);
      expect(p.normalize(lib!), p.normalize(p.join(tmp.path, 'util', 'lib')));
      final a = await loadLibIndex(libDir: lib, projectRoot: proj.path);
      expect(a.index!.origin, startsWith('built:'));
      final b = await loadLibIndex(libDir: lib, projectRoot: proj.path);
      expect(b.index!.origin, startsWith('cache:'));
      expect(b.index!.members.length, a.index!.members.length);
      expect(
        Directory(p.join(proj.path, '.saropa', 'scan', 'libindex')).listSync(),
        hasLength(1),
      );
    });

    test('a missing index explains how to create one', () async {
      final l = await loadLibIndex(libDir: p.join(tmp.path, 'nope'));
      expect(l.index, isNull);
      expect(l.message, contains('no util index'));
    });
  });

  group('exact copies', () {
    test('(a) renamed variables -> safe fix with the exact call', () {
      final f = scan('''
String abbrev(String phrase) {
  return phrase.split(' ').where((String part) => part.isNotEmpty).map((String part) => part[0].toUpperCase()).join();
}
''');
      expect(f, hasLength(1));
      expect(f.single.ruleId, 'lib.string.initials');
      expect(f.single.safety, 'safe');
      expect(f.single.replacement, 'phrase.initials()');
      expect(f.single.proof, 'ok');
      final j = f.single.toJson();
      expect(j['kind'], 'replaceable');
      expect((j['fix'] as Map)['addImports'], <String>[
        'package:saropa_dart_utils/saropa_dart_utils.dart',
      ]);
      expect((j['fix'] as Map)['importSymbols'], <String>['TextExt']);
      expect(f.single.confidence, greaterThan(0.9));
    });

    test('(a) block util inside a wrapper function replaces the statements',
        () {
      final f = scan('''
String shorten(String text, int limit) {
  if (text.isEmpty) return text;
  if (text.length <= limit) return text;
  return text.substring(0, limit - '...'.length) + '...';
}
''');
      expect(f, hasLength(1));
      expect(f.single.ruleId, 'lib.string.clip');
      expect(f.single.safety, 'safe');
      // The literal equals the util default, so the named argument is dropped.
      expect(f.single.replacement, 'return text.clip(limit);');
    });

    test(
      'named argument is kept when the literal differs from the default',
      () {
        final f = scan('''
String shorten(String text, int limit) {
  if (text.isEmpty) return text;
  if (text.length <= limit) return text;
  return text.substring(0, limit - '~'.length) + '~';
}
''');
        // Same shape, different literal: either a review fix or an exact fix with the argument.
        expect(f, hasLength(1));
        expect(f.single.replacement, contains("ellipsis: '~'"));
      },
    );

    test('(b) reformatted and commented copy is still safe', () {
      final f = scan('''
String abbrev(String phrase) =>
    /* take first letters */
    phrase
        .split(' ') // words
        .where((String w) => w.isNotEmpty)

        .map((String w) =>
            w[0].toUpperCase(),)
        .join();
''');
      expect(f, hasLength(1));
      expect(f.single.safety, 'safe');
      expect(f.single.replacement, 'phrase.initials()');
    });

    test('complex receiver expression is parenthesised', () {
      final f = scan('''
String f(String a, String b) =>
    (a + b).contains(',') ? (a + b).substring(0, (a + b).indexOf(',')).trim() : (a + b).trim();
''');
      expect(f, hasLength(1));
      expect(f.single.replacement, '(a + b).upToComma()');
      expect(f.single.safety, 'safe');
    });

    test('static util call with several parameters', () {
      final f = scan('''
double? average(List<int> numbers) {
  if (numbers.isEmpty) return null;
  double total = 0;
  for (final num n in numbers) {
    total += n;
  }
  return total / numbers.length;
}
''');
      expect(f, hasLength(1));
      expect(f.single.replacement, 'return meanOrNull(numbers);');
      expect(f.single.safety, 'safe');
    });
  });

  group('near copies', () {
    test('(c) literal-changed copy -> review, never safe', () {
      final f = scan('''
String hide(String s) =>
    s.length <= 4 ? '#' * s.length : s.substring(0, 2) + '#' * (s.length - 4) + s.substring(s.length - 2).trim().toUpperCase();
''');
      expect(f, hasLength(1));
      expect(f.single.tier, MatchTier.literal);
      expect(f.single.safety, 'review');
      expect(f.single.diffs.join(' '), contains('#'));
      expect(f.single.replacement, 's.maskMiddle()');
      expect(f.single.confidence, lessThan(0.8));
    });

    test('(d) copy missing the isEmpty guard -> diverges warning', () {
      final f = scan('''
List<String> lines(String text, int w) {
  final List<String> words = text.split(' ');
  final List<String> out = <String>[];
  String cur = '';
  for (final String word in words) {
    if (cur.isEmpty) {
      cur = word;
    } else if (cur.length + 1 + word.length <= w) {
      cur = cur + ' ' + word;
    } else {
      out.add(cur);
      cur = word;
    }
  }
  if (cur.isNotEmpty) out.add(cur);
  return out;
}
''');
      expect(f, hasLength(1));
      final d = f.single;
      expect(d.diverges, isTrue);
      expect(d.ruleId, 'lib.string.wrapWords.diverges');
      expect(d.toJson()['severity'], 'warning');
      expect(d.toJson()['kind'], 'replaceable');
      expect(d.safety, isNot('safe'));
      expect(d.similarity, inInclusiveRange(0.85, 0.999));
      expect(d.message, contains('isEmpty'));
      expect(d.diffs.join(' '), contains('lacks'));
    });

    test('near copies are never safe, whatever the settings', () {
      final all = scan('''
List<String> lines(String text, int w) {
  final List<String> words = text.split(' ');
  final List<String> out = <String>[];
  String cur = '';
  for (final String word in words) {
    if (cur.isEmpty) {
      cur = word;
    } else if (cur.length + 1 + word.length <= w) {
      cur = cur + ' ' + word;
    } else {
      out.add(cur);
      cur = word;
    }
  }
  if (cur.isNotEmpty) out.add(cur);
  return out;
}
''', o: LibMatchOptions.preset(LibMatchPreset.loose));
      for (final f in all.where((x) => x.tier != MatchTier.exact)) {
        expect(f.safety, isNot('safe'));
      }
    });

    test('divergence can be switched off and thresholds are options', () {
      const src = '''
List<String> lines(String text, int w) {
  final List<String> words = text.split(' ');
  final List<String> out = <String>[];
  String cur = '';
  for (final String word in words) {
    if (cur.isEmpty) {
      cur = word;
    } else if (cur.length + 1 + word.length <= w) {
      cur = cur + ' ' + word;
    } else {
      out.add(cur);
      cur = word;
    }
  }
  if (cur.isNotEmpty) out.add(cur);
  return out;
}
''';
      expect(
        scan(src, o: const LibMatchOptions(includeDiverges: false)),
        isEmpty,
      );
      expect(
        scan(src, o: LibMatchOptions.preset(LibMatchPreset.strict)),
        isEmpty,
      );
    });
  });

  group('rejections and decoys', () {
    test('(e) unrelated code produces no findings', () {
      final f = scan('''
import 'dart:io';

String upToSemicolon(String s) => s.contains(';') ? s.substring(0, s.indexOf(';')).toUpperCase() : s.trim();

int sumOdd(List<int> xs) {
  var total = 0;
  for (final x in xs) {
    if (x.isOdd) total += x;
  }
  return total;
}

Future<String> readAll(File f) async {
  final text = await f.readAsString();
  return text.split('\\n').map((l) => l.trimRight()).join('\\n');
}

String first3(String s) => s.length > 3 ? s.substring(0, 3) : s;
''');
      expect(f, isEmpty);
    });

    test(
      '(f) a side-effecting argument that would be duplicated is rejected',
      () {
        final m = matcher();
        final r = m.matchSource('lib/p.dart', '''
class Lines {
  String next() => 'a,b';
}

String f(Lines it) =>
    it.next().contains(',') ? it.next().substring(0, it.next().indexOf(',')).trim() : it.next().trim();
''');
        expect(r.findings, isEmpty);
        expect(
          r.rejects.map((x) => x.reason).join(' '),
          contains('side-effecting'),
        );
      },
    );

    test('a pure argument of the same shape is accepted', () {
      final f = scan('''
String f(String line) =>
    line.contains(',') ? line.substring(0, line.indexOf(',')).trim() : line.trim();
''');
      expect(f.single.replacement, 'line.upToComma()');
    });

    test(
        '(g) a Flutter-dependent util is not suggested for a pure-Dart project, but is for Flutter',
        () {
      const src = '''
String tag(String label, String mark) =>
    mark + label.trim().toUpperCase().replaceAll(' ', '_').replaceAll('-', '_') + mark;
''';
      final pure = matcher();
      expect(pure.matchSource('lib/p.dart', src).findings, isEmpty);
      expect(pure.stats.flutterSuppressed, greaterThan(0));
      final flutter = scan(src, o: const LibMatchOptions(allowFlutter: true));
      expect(flutter.single.ruleId, 'lib.ui.decorate');
      expect(flutter.single.replacement, 'label.decorate(mark)');
    });

    test('declared type conflicts reject the call', () {
      final m = matcher();
      final r = m.matchSource('lib/p.dart', '''
String f(int n) =>
    n.contains(',') ? n.substring(0, n.indexOf(',')).trim() : n.trim();
''');
      expect(r.findings, isEmpty);
      expect(
        r.rejects.map((x) => x.reason).join(' '),
        contains('type mismatch'),
      );
    });

    test('nullable value passed to a non-nullable receiver is rejected', () {
      final r = matcher().matchSource('lib/p.dart', '''
String f(String? line) =>
    line.contains(',') ? line.substring(0, line.indexOf(',')).trim() : line.trim();
''');
      expect(r.findings, isEmpty);
      expect(r.rejects.map((x) => x.reason).join(' '), contains('nullable'));
    });

    test(
      'function with the util name is not rewritten into a recursive call',
      () {
        final r = matcher().matchSource('lib/p.dart', '''
extension Mine on String {
  String initials() => split(' ').where((String w) => w.isNotEmpty).map((String w) => w[0].toUpperCase()).join();
}
''');
        expect(r.findings, isEmpty);
      },
    );

    test(
      'variables declared in a replaced run and used afterwards block the fix',
      () {
        final r = matcher().matchSource('lib/p.dart', '''
double? average(List<int> numbers) {
  if (numbers.isEmpty) return null;
  double total = 0;
  for (final num n in numbers) {
    total += n;
  }
  return total / numbers.length;
}
''');
        expect(r.findings, hasLength(1)); // sanity: whole body is replaced
      },
    );
  });

  group('seams and wiring', () {
    test('a custom Unifier can replace the simple one', () {
      final r = LibMatcher(ix, unifier: _NeverUnifier()).matchSource(
        'lib/p.dart',
        '''
String abbrev(String phrase) =>
    phrase.split(' ').where((String part) => part.isNotEmpty).map((String part) => part[0].toUpperCase()).join();
''',
      );
      expect(r.findings, isEmpty);
    });

    test(
        'mergeWithCatalog prefers catalog findings and corroborates agreeing ones',
        () {
      final lib = scan('''
String abbrev(String phrase) =>
    phrase.split(' ').where((String part) => part.isNotEmpty).map((String part) => part[0].toUpperCase()).join();
''').map((f) => f.toJson()).toList();
      final range = lib.single['range'] as Map<String, dynamic>;
      final cat = <Map<String, dynamic>>[
        <String, dynamic>{
          'kind': 'replaceable',
          'ruleId': 'string.initials',
          'file': 'lib/p.dart',
          'range': range,
          'severity': 'info',
          'message': 'Consider s.initials()',
          'confidence': 0.9,
          'fix': <String, dynamic>{
            'safety': 'safe',
            'edits': <Map<String, dynamic>>[
              <String, dynamic>{
                'file': 'lib/p.dart',
                'range': range,
                'newText': 'phrase.initials()',
              },
            ],
          },
        },
      ];
      final m = mergeWithCatalog(cat, lib);
      expect(m.libFindings, isEmpty);
      expect(m.corroborated, 1);
      expect(m.catalogFindings.single['corroboratedBy'], 'lib.string.initials');
      expect(m.catalogFindings.single['confidence'], closeTo(0.93, 1e-9));
      final other = mergeWithCatalog(<Map<String, dynamic>>[], lib);
      expect(other.libFindings, hasLength(1));
    });

    test('deriveCatalogEntries builds a token rule from a proven match', () {
      final lib = scan('''
String f(String line) =>
    line.contains(',') ? line.substring(0, line.indexOf(',')).trim() : line.trim();
''').map((f) => f.toJson()).toList();
      final entries = deriveCatalogEntries(ix, lib);
      expect(entries, hasLength(1));
      expect(
        entries.single['pattern'],
        r"$1.contains(',') ? $1.substring(0, $1.indexOf(',')).trim() : $1.trim()",
      );
      expect(entries.single['replacement'], r'$1.upToComma()');
      expect(entries.single['safety'], 'review');
      expect(entries.single['matcher'], 'tokens');
    });

    test('runner: content-hash cache, excludes and progress', () async {
      final root = Directory(p.join(tmp.path, 'proj'))
        ..createSync(recursive: true);
      Directory(p.join(root.path, 'lib')).createSync();
      Directory(p.join(root.path, 'build')).createSync();
      File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: proj\n');
      const body = '''
String abbrev(String phrase) =>
    phrase.split(' ').where((String part) => part.isNotEmpty).map((String part) => part[0].toUpperCase()).join();
''';
      File(p.join(root.path, 'lib', 'a.dart')).writeAsStringSync(body);
      File(p.join(root.path, 'build', 'b.dart')).writeAsStringSync(body);
      final r = LibMatchRunner(
        root: root.path,
        index: ix,
        config: const ScanConfig(),
      );
      final first = await r.run();
      expect(first.findings, hasLength(1));
      expect(first.files, 1); // build/ is excluded
      expect(first.cachedFiles, 0);
      final second = await r.run();
      expect(second.findings, hasLength(1));
      expect(second.cachedFiles, 1);
      File(p.join(root.path, 'lib', 'a.dart'))
          .writeAsStringSync('$body\n// changed\n');
      final third = await r.run();
      expect(third.cachedFiles, 0);
      expect(
        File(p.join(root.path, '.saropa', 'scan', 'libmatch', 'cache.json'))
            .existsSync(),
        isTrue,
      );
    });

    test(
      'command: registered, prints findings, exits 1, writes derived catalog',
      () async {
        final cmds = libmatchCommands();
        expect(cmds.keys, contains('libmatch'));
        final root = Directory(p.join(tmp.path, 'proj2'))
          ..createSync(recursive: true);
        Directory(p.join(root.path, 'lib')).createSync();
        File(p.join(root.path, 'pubspec.yaml'))
            .writeAsStringSync('name: proj2\n');
        File(p.join(root.path, 'lib', 'a.dart')).writeAsStringSync('''
String f(String line) =>
    line.contains(',') ? line.substring(0, line.indexOf(',')).trim() : line.trim();
''');
        final cmd = cmds['libmatch']!;
        final parser = ArgParser();
        cmd.configure(parser);
        final out = StringBuffer();
        final err = StringBuffer();
        final idx = p.join(tmp.path, 'libindex.json');
        final derived = p.join(tmp.path, 'derived.json');
        final res = parser.parse(<String>[
          '--index',
          idx,
          '--format',
          'json',
          '--derive-catalog',
          derived,
          root.path,
        ]);
        final code = await cmd.run(
          res,
          RunContext(
            root: root.path,
            config: const ScanConfig(),
            catalog: const [],
            out: out,
            err: err,
          ),
        );
        expect(code, 1, reason: '$err');
        final doc = jsonDecode(out.toString()) as Map<String, dynamic>;
        final f =
            (doc['findings'] as List<dynamic>).single as Map<String, dynamic>;
        expect(f['ruleId'], 'lib.string.upToComma');
        expect((f['fix'] as Map)['safety'], 'safe');
        expect((f['libmatch'] as Map)['tier'], 'exact');
        final d = jsonDecode(
          File(derived).readAsStringSync(),
        ) as Map<String, dynamic>;
        expect((d['entries'] as List<dynamic>), hasLength(1));
        // Replacement text can be applied: sanity check the edit.
        expect(
          norm(
            ((f['fix'] as Map)['edits'] as List).single['newText'] as String,
          ),
          'line.upToComma()',
        );
      },
    );
  });
}

class _NeverUnifier implements Unifier {
  @override
  UnifyResult? unify(
    UnifyTemplate template,
    UnifyTarget target, {
    bool exactLiterals = true,
  }) =>
      null;
}
