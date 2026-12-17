@Tags(['slow', 'git', 'exec'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late Directory proj;
  setUp(() => proj = copyDemo());
  tearDown(() => proj.deleteSync(recursive: true));

  group('pr-description', () {
    test('needs a previous scan', () async {
      final Run r = await cli(<String>['pr-description', '--root', proj.path]);
      expect(r.code, 2);
      expect(r.err, contains('saropa_scan scan'));
    });

    test('describes the last fix run from scan + fix manifest', () async {
      expect(
        (await cli(<String>['scan', proj.path, '--fail-on', 'none'])).code,
        0,
      );
      final Run fix = await cli(<String>['fix', proj.path, '--safety', 'safe']);
      expect(fix.code, 0, reason: fix.err);
      final String md = p.join(proj.path, 'pr.md');
      final Run r = await cli(<String>[
        'pr-description',
        '--root',
        proj.path,
        '--changelog',
        '--version',
        '1.2.3',
        '--date',
        '2030-01-02',
        '--output',
        md,
      ]);
      expect(r.code, 0, reason: r.err);
      expect(r.err, isNot(contains('no fix run found')));
      final String text = File(md).readAsStringSync();
      expect(text, contains('## Adopt saropa_dart_utils'));
      expect(text, contains('### Impact (estimates)'));
      expect(text, contains('## [1.2.3] - 2030-01-02'));

      final Run j = await cli(<String>[
        'pr-description',
        '--root',
        proj.path,
        '--json',
      ]);
      expect(j.json['applied'], greaterThan(0));
      expect(j.json['basis'], startsWith('fix run'));
      expect(j.json['markdown'], contains('Changes by rule'));
    });

    test('without a fix run it warns and describes fixable findings', () async {
      await cli(<String>['scan', proj.path, '--fail-on', 'none']);
      final Run r = await cli(<String>['pr-description', '--root', proj.path]);
      expect(r.code, 0);
      expect(r.err, contains('no fix run found'));
      expect(r.out, contains('Reviewer checklist'));
    });

    test(
      'nothing to describe after the fix run is undone is still a clean exit',
      () async {
        await cli(<String>['scan', proj.path, '--fail-on', 'none']);
        await cli(<String>['fix', proj.path, '--safety', 'safe']);
        await cli(<String>['fix', proj.path, '--undo']);
        final Run r = await cli(<String>[
          'pr-description',
          '--root',
          proj.path,
        ]);
        expect(r.code, 0);
        expect(r.err, contains('no fix run found'));
      },
    );
  });

  group('watch', () {
    test('prints one line per change and exits cleanly', () async {
      final CancelToken tok = CancelToken();
      final StringBuffer o = StringBuffer();
      final StringBuffer e = StringBuffer();
      final Future<int> run = runCli(
        <String>[
          'watch',
          proj.path,
          '--interval',
          '100',
          '--max-cycles',
          '600',
        ],
        out: o,
        err: e,
        cancel: tok,
      );
      await Future<void>.delayed(const Duration(seconds: 4));
      File(p.join(proj.path, 'lib', 'extra.dart'))
          .writeAsStringSync(extraSnippetWatch);
      await Future<void>.delayed(const Duration(seconds: 3));
      tok.cancel('SIGINT');
      final int code = await run.timeout(const Duration(seconds: 30));
      expect(code, 130);
      final List<String> lines = o.toString().trim().split('\n');
      expect(lines.first, contains('watching'));
      expect(lines.length, 2, reason: o.toString());
      expect(lines.last, contains('lib/extra.dart'));
      expect(lines.last, contains('(+1)'));
      expect(
        File(p.join(proj.path, '.saropa', 'scan', 'watch_cache.json'))
            .existsSync(),
        isTrue,
      );
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('--max-cycles stops by itself and --json emits JSON lines', () async {
      final Run r = await cli(<String>[
        'watch',
        proj.path,
        '--interval',
        '50',
        '--max-cycles',
        '2',
        '--json',
      ]);
      expect(r.code, 0);
      expect(
        (jsonDecode(r.out.trim().split('\n').first) as Map)['event'],
        'start',
      );
      expect(
        (await cli(<String>['watch', proj.path, '--interval', '5'])).code,
        2,
      );
    });
  });
}

const String extraSnippetWatch = '''
String firstOrBlank(List<String?> names) {
  return names.first ?? '';
}
''';
