/// ULF candidate provider for libmatch (kgram, ulf or both).
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/libmatch/libmatch.dart';
import 'package:saropa_scan/src/libmatch/ulf_candidates.dart';
import 'package:saropa_scan/src/ulf/ulf_corpus.dart';
import 'package:test/test.dart';

const String _barrel = "library;\n\nexport 'string/text_ext.dart';\n";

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

  /// Masks the middle.
  String maskMiddle() =>
      length <= 4 ? '*' * length : substring(0, 2) + '*' * (length - 4) + substring(length - 2).trim().toUpperCase();
}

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

late Directory tmp;
late String libDir;
late UtilIndex ix;

LibMatchOptions opts(CandidateMode m, {int ulfLevels = 2}) =>
    LibMatchOptions(candidates: m, ulfLevels: ulfLevels);

List<LibFinding> scan(String src, CandidateMode m, {int ulfLevels = 2}) =>
    LibMatcher(
      ix,
      options: opts(m, ulfLevels: ulfLevels),
    ).matchSource('lib/p.dart', src).findings;

const String _renamedInitials = '''
String abbrev(String phrase) {
  return phrase.split(' ').where((String part) => part.isNotEmpty).map((String part) => part[0].toUpperCase()).join();
}
''';

const String _wrappedClip = '''
String shorten(String text, int limit, String ell) {
  if (text.isEmpty) return text;
  if (text.length <= limit) return text;
  return text.substring(0, limit - ell.length) + ell;
}
''';

/// The util parameter `ellipsis` is bound to a literal: a variable hole cannot hash equal to it.
const String _wrappedClipLiteral = '''
String shorten3(String text, int limit) {
  if (text.isEmpty) return text;
  if (text.length <= limit) return text;
  return text.substring(0, limit - '...'.length) + '...';
}
''';

const String _noGuardWrap = '''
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

const String _literalMask = '''
String hide(String s) =>
    s.length <= 4 ? '#' * s.length : s.substring(0, 2) + '#' * (s.length - 4) + s.substring(s.length - 2).trim().toUpperCase();
''';

const String _unrelated = '''
int sumSquares(List<int> xs) {
  var total = 0;
  for (final x in xs) {
    total += x * x;
  }
  return total;
}
String greet(String name) => name.isEmpty ? 'hello' : 'hello ' + name;
''';

void main() {
  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('ulf_cand_test');
    final lib = Directory(p.join(tmp.path, 'util', 'lib'))
      ..createSync(recursive: true);
    libDir = lib.path;
    File(p.join(libDir, 'saropa_dart_utils.dart')).writeAsStringSync(_barrel);
    Directory(p.join(libDir, 'string')).createSync();
    File(p.join(libDir, 'string', 'text_ext.dart')).writeAsStringSync(_textExt);
    ix = UtilIndex(LibIndexBuilder().build(libDir));
  });
  tearDownAll(() => tmp.deleteSync(recursive: true));

  group('options', () {
    test(
        'mode is part of the cache key; the default is both (benchmark gate passed)',
        () {
      expect(const LibMatchOptions().candidates, CandidateMode.both);
      expect(
        opts(CandidateMode.ulf).cacheKey,
        isNot(opts(CandidateMode.kgram).cacheKey),
      );
      expect(
        opts(CandidateMode.both, ulfLevels: 3).cacheKey,
        isNot(opts(CandidateMode.both).cacheKey),
      );
      expect(
        const LibMatchOptions()
            .copyWith(candidates: CandidateMode.ulf)
            .candidates,
        CandidateMode.ulf,
      );
    });
  });

  group('same findings as kgram on exact copies', () {
    for (final mode in <CandidateMode>[CandidateMode.ulf, CandidateMode.both]) {
      test('renamed copy -> safe call (${mode.name})', () {
        final f = scan(_renamedInitials, mode);
        expect(f, hasLength(1));
        expect(f.single.ruleId, 'lib.string.initials');
        expect(f.single.safety, 'safe');
        expect(f.single.replacement, 'phrase.initials()');
        expect(f.single.proof, 'ok');
      });

      test(
        'statement run inside a wrapper -> safe return of the call (${mode.name})',
        () {
          final f = scan(_wrappedClip, mode);
          expect(f, hasLength(1));
          expect(f.single.ruleId, 'lib.string.clip');
          expect(f.single.safety, 'safe');
          expect(
            f.single.replacement,
            'return text.clip(limit, ellipsis: ell);',
          );
        },
      );

      test('unrelated code -> nothing (${mode.name})', () {
        expect(scan(_unrelated, mode), isEmpty);
      });
    }

    test(
        'ULF returns at least what k-gram returns for a loop-bodied top-level util',
        () {
      const src = '''
double? avg(List<num> xs) {
  if (xs.isEmpty) return null;
  double s = 0;
  for (final num x in xs) {
    s += x;
  }
  return s / xs.length;
}
''';
      final k = scan(src, CandidateMode.kgram).map((f) => f.ruleId).toSet();
      final u = scan(src, CandidateMode.ulf).map((f) => f.ruleId).toSet();
      expect(u, containsAll(k));
      expect(u, contains('lib.string.meanOrNull'));
    });
  });

  group('what only one provider sees', () {
    test(
      'literal-changed copy: ULF level 2 retrieves it, review tier, never safe',
      () {
        final f = scan(_literalMask, CandidateMode.ulf);
        expect(f, hasLength(1));
        expect(f.single.tier, MatchTier.literal);
        expect(f.single.safety, 'review');
        expect(f.single.replacement, 's.maskMiddle()');
        // level 1 only: the literal change breaks the hash equality
        expect(scan(_literalMask, CandidateMode.ulf, ulfLevels: 1), isEmpty);
      },
    );

    test(
        'util parameter bound to a literal: hash lookup misses it (a hole is a variable), k-gram and both find it',
        () {
      expect(scan(_wrappedClipLiteral, CandidateMode.ulf), isEmpty);
      for (final m in <CandidateMode>[
        CandidateMode.kgram,
        CandidateMode.both,
      ]) {
        final f = scan(_wrappedClipLiteral, m);
        expect(f, hasLength(1), reason: m.name);
        expect(f.single.safety, 'safe');
        expect(f.single.replacement, 'return text.clip(limit);');
      }
    });

    test(
        'near copy (guard removed): hash lookup cannot see it, k-gram and both can',
        () {
      expect(
        scan(_noGuardWrap, CandidateMode.ulf).where((f) => f.diverges),
        isEmpty,
      );
      final k = scan(_noGuardWrap, CandidateMode.kgram);
      final b = scan(_noGuardWrap, CandidateMode.both);
      expect(k.map((f) => f.ruleId), contains('lib.string.wrapWords.diverges'));
      expect(b.map((f) => f.ruleId), k.map((f) => f.ruleId));
      expect(b.every((f) => f.safety != 'safe'), isTrue);
    });

    test('both is a superset of each provider on the fixtures', () {
      for (final src in <String>[
        _renamedInitials,
        _wrappedClip,
        _wrappedClipLiteral,
        _noGuardWrap,
        _literalMask,
        _unrelated,
      ]) {
        final b = scan(
          src,
          CandidateMode.both,
        ).map((f) => '${f.ruleId}:${f.safety}').toSet();
        for (final m in <CandidateMode>[
          CandidateMode.kgram,
          CandidateMode.ulf,
        ]) {
          expect(
            b,
            containsAll(scan(src, m).map((f) => '${f.ruleId}:${f.safety}')),
            reason: m.name,
          );
        }
      }
    });
  });

  group('index artefact', () {
    test(
      'libindex.json carries the ULF hashes and a reload uses them',
      () async {
        final path = p.join(tmp.path, 'libindex.json');
        final d = writeLibIndexFile(libDir, path);
        expect(d.ulf, isNotNull);
        final raw =
            jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
        expect((raw['ulf'] as Map<String, dynamic>)['v'], ulfHashVersion);
        final l = await loadLibIndex(explicitIndex: path);
        expect(l.index!.hasStoredUlf, isTrue);
        final f = LibMatcher(
          l.index!,
          options: opts(CandidateMode.ulf),
        ).matchSource('lib/p.dart', _renamedInitials).findings;
        expect(f.single.replacement, 'phrase.initials()');
      },
    );

    test(
        'an older artefact without the ulf key still loads and works in every mode',
        () async {
      final path = p.join(tmp.path, 'old.json');
      final d = writeLibIndexFile(libDir, path);
      final j = d.toJson()..remove('ulf');
      File(path).writeAsStringSync(jsonEncode(j));
      final l = await loadLibIndex(explicitIndex: path);
      expect(l.index, isNotNull);
      expect(l.index!.hasStoredUlf, isFalse);
      for (final m in CandidateMode.values) {
        final f = LibMatcher(
          l.index!,
          options: opts(m),
        ).matchSource('lib/p.dart', _renamedInitials).findings;
        expect(f.single.replacement, 'phrase.initials()', reason: m.name);
      }
    });

    test('hashes from another hasher version are ignored and recomputed', () {
      final d = LibIndexBuilder().build(libDir);
      d.ulf = <String, dynamic>{'v': ulfHashVersion + 99, 'refs': <dynamic>[]};
      final i = UtilIndex(d);
      expect(i.hasStoredUlf, isFalse);
      final f = LibMatcher(
        i,
        options: opts(CandidateMode.ulf),
      ).matchSource('lib/p.dart', _renamedInitials).findings;
      expect(f, hasLength(1));
      expect((d.ulf!['refs'] as List<dynamic>), isNotEmpty);
    });

    test('toJson/fromJson round trip yields the same regions', () {
      final h = UlfLibHashes.build(ix.members);
      final back = UlfLibHashes.fromJson(h.toJson(), ix.members.length)!;
      final a = h
          .regionsFor('p.dart', _renamedInitials)
          .map((r) => '${r.member}:${r.startOffset}:${r.level}')
          .toList();
      final b = back
          .regionsFor('p.dart', _renamedInitials)
          .map((r) => '${r.member}:${r.startOffset}:${r.level}')
          .toList();
      expect(a, isNotEmpty);
      expect(b, a);
      expect(
        UlfLibHashes.fromJson(<String, dynamic>{
          'v': ulfHashVersion,
          'refs': <dynamic>[
            <dynamic>[999, 1, '1', '2', 0],
          ],
        }, 3),
        isNull,
      );
    });
  });

  group('scratch corpus reuse', () {
    test(
        'hashing files one after another through a cleared corpus equals fresh corpora',
        () {
      final shared = UlfCorpus();
      for (final src in <String>[
        _renamedInitials,
        _wrappedClip,
        _renamedInitials,
      ]) {
        shared.clear();
        shared.addFile('a.dart', src);
        final fresh = UlfCorpus()..addFile('a.dart', src);
        expect(shared.table.length, fresh.table.length);
        for (var n = 0; n < fresh.table.length; n++) {
          for (var l = 0; l < 4; l++) {
            expect(shared.table.lo(n, l), fresh.table.lo(n, l));
            expect(shared.table.hi(n, l), fresh.table.hi(n, l));
          }
        }
      }
    });
  });
}
