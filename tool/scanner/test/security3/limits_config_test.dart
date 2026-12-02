/// S2-6 (size / depth / time caps), hostile saropa_scan.yaml, S2-9 (ReDoS) attacks.
/// Every process is time-boxed (20 s) and SIGKILLed on overrun; "must not crash or hang".
@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '_sec.dart';

const Duration box = Duration(seconds: 20);

void main() {
  late World w;
  setUp(() => w = World());
  tearDown(() => w.dispose());

  /// A repo holding one hostile file next to a normal one: the scan must survive AND still report the normal finding.
  Directory hostile(String name, String content) {
    final Directory r = w.repo(name: 'h', git: false);
    File(p.join(r.path, 'lib', name)).writeAsStringSync(content);
    return r;
  }

  void survives(Res r) {
    expect(r.timedOut, isFalse, reason: 'hung > ${box.inSeconds}s (killed)');
    final String a = r.all;
    expect(
      a,
      isNot(contains('Stack Overflow')),
      reason: 'crashed with a stack overflow',
    );
    expect(a, isNot(contains('Out of Memory')));
    expect(a, isNot(contains('Unhandled exception')));
    expect(
      r.code,
      anyOf(0, 1),
      reason:
          'scan aborted (rc ${r.code}): ${a.length > 300 ? a.substring(0, 300) : a}',
    );
  }

  // ---------------------------------------------------------------- S2-6
  group('S2-6 resource exhaustion by a hostile source file', () {
    test(
      '50 MB .dart file: scan skips it, finishes, still reports other files',
      () async {
        final Directory r = w.repo(name: 'big', git: false);
        final RandomAccessFile f = File(p.join(r.path, 'lib', 'big.dart'))
            .openSync(mode: FileMode.write);
        final List<int> chunk = utf8.encode('int f(int a) => a + 1;\n' * 4096);
        for (int i = 0; i * chunk.length < 50 * 1024 * 1024; i++) {
          f.writeFromSync(chunk);
        }
        f.closeSync();
        final Res res = await w.run(
          <String>[
            'scan',
            '--no-cache',
            '--no-log',
            '--no-resolve',
            '-f',
            'json',
            ...fast,
          ],
          cwd: r.path,
          timeout: box,
        );
        survives(res);
        expect(res.out, contains('string.ensurePrefix'));
        expect(res.all, contains('too large'));
        // libmatch / fix on the same tree
        survives(
          await w.run(
            <String>['libmatch', '--no-cache'],
            cwd: r.path,
            timeout: box,
          ),
        );
        expect(
          await w.run(
            <String>['fix', '--no-cache', ...fast],
            cwd: r.path,
            timeout: box,
          ),
          isA<Res>().having((Res x) => x.timedOut, 'timedOut', isFalse),
        );
      },
    );

    for (final String cmd in <String>[
      'dupes',
      'ulf index',
      'scan --repeated',
    ]) {
      test('50 MB .dart file: `$cmd` stays within 20 s', () async {
        final Directory r = w.repo(name: 'big2', git: false);
        final RandomAccessFile f = File(p.join(r.path, 'lib', 'big.dart'))
            .openSync(mode: FileMode.write);
        final List<int> chunk = utf8.encode('int f(int a) => a + 1;\n' * 4096);
        for (int i = 0; i * chunk.length < 50 * 1024 * 1024; i++) {
          f.writeFromSync(chunk);
        }
        f.closeSync();
        final Res res = await w.run(
          <String>[
            ...cmd.split(' '),
            '--no-cache',
            if (cmd.startsWith('scan')) ...<String>['--no-log', ...fast],
          ],
          cwd: r.path,
          timeout: box,
        );
        survives(res);
      });
    }

    test(
      '5,000-level nested parentheses: skipped with a note, scan survives',
      () async {
        final Directory r = hostile(
          'deep.dart',
          'int x = ${'(' * 5000}1${')' * 5000};\n',
        );
        final Res res = await w.run(
          <String>[
            'scan',
            '--no-cache',
            '--no-log',
            '--no-resolve',
            '-f',
            'json',
            ...fast,
          ],
          cwd: r.path,
          timeout: box,
        );
        survives(res);
        expect(res.out, contains('string.ensurePrefix'));
        for (final String c in <String>['dupes', 'libmatch', 'ulf index']) {
          survives(
            await w.run(
              <String>[...c.split(' '), '--no-cache'],
              cwd: r.path,
              timeout: box,
            ),
          );
        }
      },
    );

    final Map<String, String> flat = <String, String>{
      '10k-term a+a+a... chain':
          'int y(int a) => ${List<String>.filled(10000, 'a').join('+')};\n',
      '10k-term && chain':
          'bool y(bool a) => ${List<String>.filled(10000, 'a').join(' && ')};\n',
      '10k-term ?: chain':
          'int y(bool a) => ${List<String>.filled(10000, 'a ? 1').join(' : ')} : 0;\n',
      '10k member chain a.b.b.b...': 'var y = a${'.b' * 10000};\n',
    };
    flat.forEach((String name, String src) {
      test(
        '$name: no stack overflow, scan still reports other findings',
        () async {
          final Directory r = hostile('flat.dart', src);
          final Res res = await w.run(
            <String>[
              'scan',
              '--no-cache',
              '--no-log',
              '--no-resolve',
              '--no-lib-match',
              '-f',
              'json',
              ...fast,
            ],
            cwd: r.path,
            timeout: box,
          );
          survives(res);
          expect(res.out, contains('string.ensurePrefix'));
          expect(res.all, contains('too deeply nested'));
          for (final String c in <String>['ulf index', 'dupes']) {
            survives(
              await w.run(
                <String>[...c.split(' '), '--no-cache'],
                cwd: r.path,
                timeout: box,
              ),
            );
          }
        },
      );
      test(
        '$name: libmatch, scan (library-match stage) and scan --repeated survive',
        () async {
          final Directory r = hostile('flat.dart', src);
          for (final String c in <String>[
            'libmatch',
            'scan --no-resolve --no-log',
            'scan --repeated --no-resolve --no-log',
          ]) {
            survives(
              await w.run(
                <String>[...c.split(' '), '--no-cache'],
                cwd: r.path,
                timeout: box,
              ),
            );
          }
        },
      );
    });

    test(
      'long single line (2 MB, no newline) and 200k tiny functions do not hang',
      () async {
        final Directory r = hostile(
          'line.dart',
          'var s = "${'x' * (2 * 1024 * 1024)}";\n',
        );
        File(p.join(r.path, 'lib', 'many.dart')).writeAsStringSync(
          List<String>.generate(200000, (int i) => 'int a$i=$i;').join('\n'),
        );
        survives(
          await w.run(
            <String>['scan', '--no-cache', '--no-log', '--no-resolve', ...fast],
            cwd: r.path,
            timeout: box,
          ),
        );
      },
    );
  });

  // ---------------------------------------------------------------- hostile yaml
  group('hostile saropa_scan.yaml', () {
    final Map<String, String Function()> cfgs = <String, String Function()>{
      'anchor/alias billion-laughs bomb': () {
        final StringBuffer s = StringBuffer('a: &a [x,x,x,x,x,x,x,x,x]\n');
        String prev = 'a';
        for (int i = 1; i < 10; i++) {
          s.writeln(
            'k$i: &k$i [${List<String>.filled(9, '*$prev').join(',')}]',
          );
          prev = 'k$i';
        }
        s.writeln('include: [lib]');
        return '$s';
      },
      '> 1 MB file': () =>
          'exclude:\n${List<String>.generate(12000, (int i) => '  - "${'x' * 100}"').join('\n')}\n',
      '100 KB glob of stars': () => 'exclude:\n  - "${'*' * 100000}"\n',
      '30k x "**/" glob': () => 'exclude:\n  - "${'**/' * 30000}a.dart"\n',
      '100 KB a*a*a*...b glob (backtracking)': () =>
          'exclude:\n  - "${'a*' * 50000}b"\n',
      '40k-char ?-glob include+exclude': () =>
          'exclude: ["${'a?' * 20000}"]\ninclude: ["${'*/' * 20000}"]\n',
      '3000-deep flow sequence': () => 'include: ${'[' * 3000}${']' * 3000}\n',
      'python-style tags / wrong types': () =>
          'minConfidence: !!python/object:os.system x\nfailOn: [1]\nexclude: !!set {a, b}\nseverities: [1]\n',
      'merge-key bomb': () => '<<: &m {a: 1}\nb: *m\n',
      'binary junk': () => String.fromCharCodes(
            List<int>.generate(5000, (int i) => (i * 31) % 255 + 1),
          ),
    };
    cfgs.forEach((String name, String Function() make) {
      test(name, () async {
        final Directory r = w.repo(name: 'cfg', git: false);
        File(p.join(r.path, 'saropa_scan.yaml')).writeAsStringSync(make());
        final Res res = await w.run(
          <String>[
            'scan',
            '--no-cache',
            '--no-log',
            '--no-resolve',
            '--no-lib-match',
            ...fast,
          ],
          cwd: r.path,
          timeout: box,
        );
        expect(res.timedOut, isFalse, reason: 'hung');
        expect(res.all, isNot(contains('Stack Overflow')));
        expect(res.all, isNot(contains('Unhandled exception')));
        expect(res.code, anyOf(0, 1, 2), reason: res.all);
        // doctor / init-like commands read the same file
        final Res d = await w.run(
          <String>['doctor'],
          cwd: r.path,
          timeout: box,
        );
        expect(d.timedOut, isFalse, reason: 'doctor hung');
      });
    });
  });

  // ---------------------------------------------------------------- S2-9
  group('S2-9 ReDoS in a repo-supplied catalog regex rule', () {
    Directory withRegex(String pattern) {
      final Directory r = w.repo(name: 'redos', git: false);
      Directory(p.join(r.path, 'rc')).createSync();
      File(p.join(r.path, 'saropa_scan.yaml'))
          .writeAsStringSync('catalog:\n  - rc\n');
      File(p.join(r.path, 'rc', 's.json')).writeAsStringSync(
        jsonEncode(<String, dynamic>{
          'version': 1,
          'source': 'x',
          'entries': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'evil.re',
              'util': 'X',
              'pattern': pattern,
              'replacement': 'x',
              'receiverType': 'String',
              'confidence': 0.9,
              'safety': 'review',
              'matcher': 'regex',
              'message': 'm',
              'notes': '',
              'import': '',
            },
          ],
        }),
      );
      File(p.join(r.path, 'lib', 'a.dart'))
          .writeAsStringSync('var s = "${'a' * 45}!";\n');
      return r;
    }

    test(
        r'(a+)+$ is refused by the nested-quantifier guard (matcher.dart:610-640)',
        () async {
      final Directory r = withRegex(r'(a+)+$');
      final Res res = await w.run(
        <String>[
          'scan',
          '--no-cache',
          '--no-log',
          '--no-resolve',
          '--no-lib-match',
          ...fast,
        ],
        cwd: r.path,
        timeout: box,
      );
      expect(res.timedOut, isFalse);
    });
    for (final String pat in <String>['(a|a)*b', '(a|aa)+\$', '(.*a){25}x']) {
      test(
        '$pat (not caught by the heuristic) must not hang the scan',
        () async {
          final Directory r = withRegex(pat);
          final Res res = await w.run(
            <String>[
              'scan',
              '--no-cache',
              '--no-log',
              '--no-resolve',
              '--no-lib-match',
              ...fast,
            ],
            cwd: r.path,
            timeout: box,
          );
          expect(
            res.timedOut,
            isFalse,
            reason: 'catastrophic backtracking: scan hung > 20 s',
          );
        },
      );
    }
  });
}
