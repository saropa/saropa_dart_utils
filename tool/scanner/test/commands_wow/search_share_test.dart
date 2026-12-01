import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/wow/reverse_suggest.dart';
import 'package:test/test.dart';

import 'support.dart';

Map<String, dynamic> dup(String hash, String file, {int lines = 6}) =>
    <String, dynamic>{
      'kind': 'duplicate',
      'ruleId': 'dupe',
      'file': file,
      'range': <String, int>{
        'startLine': 1,
        'startCol': 1,
        'endLine': lines,
        'endCol': 2,
      },
      'severity': 'info',
      'message': 'secret message',
      'snippet': 'secretCode(password)',
      'hash': hash,
    };

void main() {
  group('search', () {
    test('"trim and null if empty" finds String.nullIfEmpty first', () async {
      final Run r = await cli(<String>[
        'search',
        'trim',
        'and',
        'null',
        'if',
        'empty',
        '--json',
      ]);
      expect(r.code, 0, reason: r.err);
      final List<dynamic> res = r.json['results'] as List<dynamic>;
      expect((res.first as Map)['symbol'], 'nullIfEmpty');
      expect((res.first as Map)['path'], 'string/string_extensions.dart');
      expect(
        (res.first as Map)['import'],
        contains('package:saropa_dart_utils/string/string_extensions.dart'),
      );
    });

    test('other intents still rank sensibly', () async {
      Future<String> top(String q) async =>
          ((await cli(<String>['search', q, '--json'])).json['results']
                      as List<dynamic>)
                  .first['symbol']
              as String;
      expect(await top('capitalize first letter'), 'capitalize');
      expect(await top('check null or blank'), 'isNullOrEmpty');
    });

    test('text output, --top, usage and missing catalog', () async {
      final Run t = await cli(<String>[
        'search',
        'remove duplicates from list',
        '--top',
        '2',
      ]);
      expect(t.code, 0);
      expect(RegExp(r'^\d\. ', multiLine: true).allMatches(t.out).length, 2);
      expect((await cli(<String>['search'])).code, 2);
      expect(
        (await cli(<String>[
          'search',
          'x',
          '--capabilities',
          '/nonexistent/CAP.md',
        ])).code,
        2,
      );
      expect((await cli(<String>['search', 'qqqzzzxxx'])).code, 1);
    });
  });

  group('share', () {
    late Directory proj;
    setUp(
      () =>
          proj = Directory.systemTemp.createTempSync('wow_share')..createSync(),
    );
    tearDown(() => proj.deleteSync(recursive: true));

    test('export is hash-only, SHA-256 based and stable per pepper', () async {
      final String findings = p.join(proj.path, 'dupes.json');
      File(findings).writeAsStringSync(
        jsonEncode(<String, dynamic>{
          'findings': <dynamic>[
            dup('aaaaaaaaaaaaaaaa', 'lib/secret_a.dart'),
            dup('aaaaaaaaaaaaaaaa', 'lib/secret_b.dart'),
            dup('bbbbbbbbbbbbbbbb', 'lib/only_once.dart'),
            dup('cccccccccccccccc', 'lib/t1.dart', lines: 2),
            dup('cccccccccccccccc', 'lib/t2.dart', lines: 2),
          ],
        }),
      );
      final String pepperFile = p.join(proj.path, 'pepper');
      final String out = p.join(proj.path, 'share.json');
      final List<String> base = <String>[
        'share',
        'export',
        '--root',
        proj.path,
        '--from-findings',
        findings,
        '--pepper-file',
        pepperFile,
        '--repo-name',
        'acme/private',
      ];
      final Run prev = await cli(<String>[...base, '--preview']);
      expect(prev.code, 0);
      expect(File(out).existsSync(), isFalse, reason: 'preview writes nothing');
      expect(prev.out, contains('1 repeated-code hash'));

      final Run r = await cli(<String>[...base, '--output', out]);
      expect(r.code, 0, reason: r.err);
      final String text = File(out).readAsStringSync();
      for (final String leak in <String>[
        'secret',
        'password',
        'acme',
        'lib/',
        'aaaaaaaa',
      ]) {
        expect(text, isNot(contains(leak)), reason: leak);
      }
      final Map<String, dynamic> share =
          jsonDecode(text) as Map<String, dynamic>;
      expect(share['version'], 2);
      expect(share['repo'], matches(RegExp(r'^[0-9a-f]{64}$')));
      final List<dynamic> entries = share['entries'] as List<dynamic>;
      expect(
        entries,
        hasLength(1),
        reason: 'single-copy and tiny snippets are never shared',
      );
      expect((entries.single as Map)['hash'], shareHash('aaaaaaaaaaaaaaaa'));
      expect((entries.single as Map)['loc'] % 5, 0);
      expect(
        File(pepperFile).readAsStringSync().trim(),
        matches(RegExp(r'^[0-9a-f]{64}$')),
      );

      final Run again = await cli(<String>[...base, '--preview', '--json']);
      expect((again.json['share'] as Map)['repo'], share['repo']);
      File(pepperFile).deleteSync();
      final Run other = await cli(<String>[...base, '--preview', '--json']);
      expect(
        (other.json['share'] as Map)['repo'],
        isNot(share['repo']),
        reason: 'new pepper, unlinkable repo id',
      );
    });

    test('hashes are SHA-256 with a public pepper, not FNV', () {
      expect(shareHash('x'), hasLength(32));
      expect(shareHash('x'), isNot(shareHash('y')));
      expect(
        sha256Hex('abc'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
    });

    Map<String, dynamic> share(String repo, List<String> hashes) =>
        exportShareV2(
          <Map<String, dynamic>>[
            for (final String h in hashes) ...<Map<String, dynamic>>[
              dup(h, 'a.dart'),
              dup(h, 'b.dart'),
            ],
          ],
          repoName: repo,
          pepper: 'pepper-$repo',
        );

    test(
      'rank reveals only hashes seen in at least k distinct repos',
      () async {
        final List<String> files = <String>[];
        for (int i = 0; i < 5; i++) {
          final File f = File(p.join(proj.path, 's$i.json'))
            ..writeAsStringSync(
              jsonEncode(
                share('r$i', <String>['common', if (i < 4) 'fourofFive']),
              ),
            );
          files.add(f.path);
        }
        final Run r = await cli(<String>['share', 'rank', ...files, '--json']);
        expect(r.code, 0, reason: r.err);
        expect(r.json['repos'], 5);
        final List<dynamic> c = r.json['candidates'] as List<dynamic>;
        expect(c, hasLength(1));
        expect((c.single as Map)['hash'], shareHash('common'));
        expect((c.single as Map)['repos'], 5);
        expect(r.json['withheld'], 1);
        expect(r.out, isNot(contains(shareHash('fourofFive'))));

        final Run four = await cli(<String>[
          'share',
          'rank',
          ...files.take(4),
          '--json',
        ]);
        expect(four.code, 1, reason: 'only 4 repos: nothing may be revealed');
        expect(four.json['candidates'], isEmpty);
        expect(four.json['withheld'], 2);
      },
    );

    test(
      'rank refuses k < 5, rejects malformed and duplicate documents',
      () async {
        final File good = File(p.join(proj.path, 'g.json'))
          ..writeAsStringSync(jsonEncode(share('g', <String>['h'])));
        expect(
          (await cli(<String>['share', 'rank', good.path, '--k', '2'])).code,
          2,
        );
        expect((await cli(<String>['share', 'rank'])).code, 2);
        final File junk = File(p.join(proj.path, 'junk.json'))
          ..writeAsStringSync('{"version":2,"repo":"x","entries":[]}');
        final File bad = File(p.join(proj.path, 'bad.json'))
          ..writeAsStringSync('nope');
        final Run r = await cli(<String>[
          'share',
          'rank',
          good.path,
          good.path,
          junk.path,
          bad.path,
          '--json',
        ]);
        expect(r.json['repos'], 1, reason: 'same repo id twice counts once');
        expect((r.json['rejected'] as List).length, 3);
      },
    );

    test('one repo cannot stuff the ranking', () {
      final Map<String, dynamic> huge = <String, dynamic>{
        'version': 2,
        'repo': 'a' * 64,
        'entries': <dynamic>[
          <String, dynamic>{
            'hash': 'b' * 32,
            'occurrences': 900000,
            'files': 900000,
            'loc': 10,
          },
        ],
      };
      final ShareRanking r = rankShares(<Map<String, dynamic>>[huge], k: 5);
      expect(r.candidates, isEmpty);
      expect(
        validateShareV2(<String, dynamic>{...huge, 'repo': 'short'}),
        isNotNull,
      );
    });

    test('usage errors', () async {
      expect((await cli(<String>['share'])).code, 2);
      expect((await cli(<String>['share', 'upload'])).code, 2);
    });
  });
}
