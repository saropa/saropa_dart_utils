import 'package:test/test.dart';

import 'support.dart';

void main() {
  const List<String> commands = <String>[
    'stats',
    'heatmap',
    'ci',
    'hooks',
    'verify-equivalence',
    'helpers',
    'search',
    'share',
    'pr-description',
    'watch',
  ];

  for (final String cmd in commands) {
    test('$cmd --help documents flags without internal names', () async {
      final Run r = await cli(<String>[cmd, '--help']);
      expect(r.code, 0);
      expect(r.out, startsWith('saropa_scan $cmd - '));
      expect(r.out, contains('--help'));
      expect(
        r.out,
        isNot(
          matches(
            RegExp(r'\bWS-[A-Z]\b|workstream|Feature \d', caseSensitive: false),
          ),
        ),
      );
    });
  }

  test('bad options are usage errors (exit 2)', () async {
    expect((await cli(<String>['stats', '--nope'])).code, 2);
    expect((await cli(<String>['heatmap', '/definitely/missing'])).code, 2);
  });
}
