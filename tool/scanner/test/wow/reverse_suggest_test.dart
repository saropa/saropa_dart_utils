import 'dart:convert';

import 'package:saropa_scan/src/wow/reverse_suggest.dart';
import 'package:test/test.dart';

Map<String, dynamic> dup(
  String hash,
  String file, {
  int loc = 6,
  String kind = 'duplicate',
}) =>
    <String, dynamic>{
      'kind': kind,
      'file': file,
      'hash': hash,
      'snippet': 'secret code body',
      'range': <String, int>{'startLine': 1, 'endLine': loc},
    };

void main() {
  test('export is anonymised (no code, paths, repo name)', () {
    final Map<String, dynamic> s = exportShare(
      <Map<String, dynamic>>[
        dup('h1', 'lib/secret_path.dart'),
        dup('h1', 'lib/b.dart'),
        <String, dynamic>{'kind': 'replaceable', 'hash': 'zz'},
      ],
      repoName: 'acme/app',
      salt: 's',
    );
    final String text = jsonEncode(s);
    expect(text, isNot(contains('secret')));
    expect(text, isNot(contains('acme')));
    final Map<String, dynamic> e =
        (s['entries'] as List<dynamic>).single as Map<String, dynamic>;
    expect(e['occurrences'], 2);
    expect(e['files'], 2);
  });

  test('cross-repo repetition outranks single-repo volume', () {
    final Map<String, dynamic> a = exportShare(
      <Map<String, dynamic>>[
        dup('shared', 'a.dart'),
        for (int i = 0; i < 10; i++) dup('local', 'a$i.dart'),
      ],
      repoName: 'a',
      salt: 's',
    );
    final Map<String, dynamic> b = exportShare(
      <Map<String, dynamic>>[dup('shared', 'b.dart')],
      repoName: 'b',
      salt: 's',
    );
    final Map<String, dynamic> c = exportShare(
      <Map<String, dynamic>>[dup('shared', 'c.dart')],
      repoName: 'c',
      salt: 's',
    );
    final List<UtilCandidate> r = rankCandidates(
      <Map<String, dynamic>>[a, b, c],
      localFindings: <Map<String, dynamic>>[dup('shared', 'a.dart')],
    );
    expect(r.first.hash, 'shared');
    expect(r.first.repos, 3);
    expect(r.first.localSnippet, 'secret code body');
    expect(r[1].localSnippet, isNull);
    expect(
      rankCandidates(<Map<String, dynamic>>[a, b, c], minRepos: 2).length,
      1,
    );
    expect(renderCandidates(r), contains('remote only'));
  });

  test('same salt gives same repo id, different salt differs', () {
    expect(
      exportShare(<Map<String, dynamic>>[], repoName: 'x', salt: '1')['repo'],
      exportShare(<Map<String, dynamic>>[], repoName: 'x', salt: '1')['repo'],
    );
    expect(
      exportShare(<Map<String, dynamic>>[], repoName: 'x', salt: '1')['repo'],
      isNot(
        exportShare(<Map<String, dynamic>>[], repoName: 'x', salt: '2')['repo'],
      ),
    );
  });
}
