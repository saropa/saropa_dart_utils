/// S2-1 / S2-2 / S2-3 / S2-4 attacks against the REAL executable (see _sec.dart).
/// Run: `PATH=/opt/dart-x/dart-sdk/bin:$PATH dart test -j 1 test/security3`.
@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '_sec.dart';

void main() {
  late World w;
  setUp(() => w = World());
  tearDown(() => w.dispose());

  // ---------------------------------------------------------------- S2-1
  group('S2-1 --changed-since option / command injection', () {
    final List<String> refs = <String>[
      '--output=@OUT@',
      '-p',
      '--help',
      '--ext-diff',
      'HEAD;touch @PWN@',
      r'$(touch @PWN@)',
      '--',
      'HEAD\n--output=@OUT@',
      '-O@OUT@',
    ];
    for (final String raw in refs) {
      test(
        'ref ${jsonEncode(raw)} is rejected and nothing is written',
        () async {
          final Directory r = w.repo();
          File(p.join(r.path, 'lib', 'a.dart')).writeAsStringSync(
            '${ensurePrefixSrc}// edit\n',
          ); // a working-tree diff exists
          final String out = p.join(w.outside, 'x'),
              pwn = p.join(w.outside, 'pwn');
          final String ref =
              raw.replaceAll('@OUT@', out).replaceAll('@PWN@', pwn);
          for (final List<String> form in <List<String>>[
            <String>['--changed-since=$ref'],
            <String>['--changed-since', ref],
          ]) {
            final Res res = await w.run(<String>[
              'scan',
              r.path,
              '--no-resolve',
              '--no-lib-match',
              '--no-log',
              ...fast,
              ...form,
            ], cwd: r.path);
            expect(res.timedOut, isFalse);
            expect(
              File(out).existsSync(),
              isFalse,
              reason: 'git diff --output wrote a file: ${res.all}',
            );
            expect(
              File(pwn).existsSync(),
              isFalse,
              reason: 'shell metacharacters executed',
            );
          }
          expect(listing(w.outside), isEmpty);
        },
      );
    }

    test(
        'a valid ref still works (control: the defence is not just "always fail")',
        () async {
      final Directory r = w.repo();
      File(p.join(r.path, 'lib', 'a.dart'))
          .writeAsStringSync('${ensurePrefixSrc}// edit\n');
      final Res res = await w.run(<String>[
        'scan',
        r.path,
        '--no-resolve',
        '--no-lib-match',
        '--no-log',
        '-f',
        'json',
        ...fast,
        '--changed-since=HEAD',
      ], cwd: r.path);
      expect(res.all, isNot(contains('failed')));
      expect(res.out, contains('lib/a.dart'));
    });

    test(
        'extension: ref validated (isSafeGitRef) + changedSince machine-scoped, no write',
        () {
      final String root = p.normalize(
        p.join(Directory.current.path, '..', '..', 'extension'),
      );
      final File cli = File(p.join(root, 'src', 'core', 'cli.ts'));
      if (!cli.existsSync()) {
        markTestSkipped('extension/ not present');
        return;
      }
      final String src = cli.readAsStringSync();
      expect(src, contains("!ref.startsWith('-')"));
      expect(src, contains(r"/^[A-Za-z0-9._/~^@{}-]+$/"));
      expect(
        src,
        contains(r'`--changed-since=${o.changedSince}`'),
        reason: '--opt=value form so a ref can never be parsed as a flag',
      );
      expect(
        File(p.join(root, 'src', 'core', 'settings.ts')).readAsStringSync(),
        contains("'changedSince'"),
        reason: 'MACHINE_ONLY_KEYS',
      );
      expect(
        File(p.join(root, 'package.json')).readAsStringSync(),
        contains('"saropaUtils.changedSince"'),
      );
    });
  });

  // ---------------------------------------------------------------- S2-2
  group('S2-2 planted <file>.saropa_tmp symlink', () {
    test('comments strip does not write through it', () async {
      final Directory r = w.repo(name: 'p2');
      final File victim = File(p.join(w.outside, 'victim.txt'))
        ..writeAsStringSync('PRECIOUS');
      final File src = File(p.join(r.path, 'lib', 'a.dart'))
        ..writeAsStringSync(
          '// saropa_scan: string.ensurePrefix (was: x) [abcdef0]\nvoid main() {}\n',
        );
      for (final String n in <String>[
        '${src.path}.saropa_tmp',
        '${src.path}.tmp',
        '${src.path}.saropa_tmp.1',
      ]) {
        Link(n).createSync(victim.path);
      }
      final Res res = await w.run(<String>[
        'comments',
        'strip',
        r.path,
      ], cwd: r.path);
      expect(res.timedOut, isFalse);
      expect(victim.readAsStringSync(), 'PRECIOUS', reason: res.all);
      expect(listing(w.outside), <String>['victim.txt:8']);
    });

    test('fix does not write through it', () async {
      final Directory r = w.repo(name: 'p2b');
      final File victim = File(p.join(w.outside, 'victim.txt'))
        ..writeAsStringSync('PRECIOUS');
      Link(p.join(r.path, 'lib', 'a.dart.saropa_tmp')).createSync(victim.path);
      final Res res = await w.run(<String>[
        'fix',
        r.path,
        ...fast,
      ], cwd: r.path);
      expect(res.timedOut, isFalse);
      expect(victim.readAsStringSync(), 'PRECIOUS', reason: res.all);
    });

    test(
      'fix on a symlinked SOURCE file leaves the link target untouched',
      () async {
        final Directory r = w.repo(name: 'p2c', commit: false);
        final File victim = File(p.join(w.outside, 'v.dart'))
          ..writeAsStringSync(ensurePrefixSrc);
        File(p.join(r.path, 'lib', 'a.dart')).deleteSync();
        Link(p.join(r.path, 'lib', 'a.dart')).createSync(victim.path);
        final Res res = await w.run(<String>[
          'fix',
          r.path,
          ...fast,
        ], cwd: r.path);
        expect(victim.readAsStringSync(), ensurePrefixSrc, reason: res.all);
        final Res res2 = await w.run(<String>[
          'comments',
          'strip',
          r.path,
        ], cwd: r.path);
        expect(victim.readAsStringSync(), ensurePrefixSrc, reason: res2.all);
      },
    );

    test(
        'scan does not follow a symlinked source dir (no findings read from outside)',
        () async {
      final Directory r = w.repo(name: 'p2d', commit: false);
      File(p.join(r.path, 'lib', 'a.dart')).deleteSync();
      Directory(p.join(w.outside, 'ext')).createSync();
      File(p.join(w.outside, 'ext', 'o.dart'))
          .writeAsStringSync(ensurePrefixSrc);
      Link(p.join(r.path, 'lib', 'linked'))
          .createSync(p.join(w.outside, 'ext'));
      final Res res = await w.run(<String>[
        'scan',
        r.path,
        '--no-resolve',
        '--no-lib-match',
        '--no-log',
        '-f',
        'json',
        ...fast,
      ], cwd: r.path);
      expect(res.out, isNot(contains('linked/o.dart')));
    });
  });

  // ---------------------------------------------------------------- S2-3
  group(
      'S2-3 .saropa/scan is a symlink to another dir (state writes must refuse)',
      () {
    // command lines run with the project as cwd. `holes` = documented failures kept but skipped.
    final Map<String, List<String>> cmds = <String, List<String>>{
      'scan': <String>['scan', '--no-resolve', ...fast],
      'scan --repeated': <String>[
        'scan',
        '--repeated',
        '--no-resolve',
        ...fast,
      ],
      'dupes': <String>['dupes'],
      'libmatch': <String>['libmatch'],
      'fix': <String>['fix', ...fast],
      'stats (history)': <String>['stats'],
      'doctor': <String>['doctor'],
      'tests': <String>['tests'],
      'helpers': <String>['helpers'],
      'ulf index': <String>['ulf', 'index'],
      'comments strip': <String>['comments', 'strip'],
      'watch': <String>['watch', '--max-cycles', '1', '--interval', '50'],
      'share export (default out .saropa/scan/share.json)': <String>[
        'share',
        'export',
      ],
      'heatmap (default out .saropa/scan/heatmap.html)': <String>['heatmap'],
      'ci check --write-baseline .saropa/scan/baseline.json (as printed by ci init)':
          <String>[
        'ci',
        'check',
        '--write-baseline',
        '.saropa/scan/baseline.json',
      ],
      'scan --write-baseline .saropa/scan/bl.json': <String>[
        'scan',
        '--no-resolve',
        '--no-lib-match',
        ...fast,
        '--write-baseline',
        '.saropa/scan/bl.json',
      ],
      'stats --badge .saropa/scan/b.svg': <String>[
        'stats',
        '--badge',
        '.saropa/scan/b.svg',
      ],
    };
    cmds.forEach((String name, List<String> args) {
      test(name, () async {
        final Directory r = w.repo(name: 'p3');
        Link(p.join(r.path, '.saropa', 'scan'))
            .createSync(w.outside, recursive: true);
        final List<String> a = <String>[...args];
        final Res res = await w.run(a, cwd: r.path);
        expect(res.timedOut, isFalse, reason: res.all);
        expect(
          listing(w.outside),
          isEmpty,
          reason:
              'wrote through symlinked .saropa/scan: ${listing(w.outside)}\n${res.all}',
        );
      });
    });

    test(
        'pre-existing symlinked children of a real .saropa/scan (cache/history/last_run/run.log/libindex/provenance/undo)',
        () async {
      final Directory r = w.repo(name: 'p3b');
      final Directory st = Directory(p.join(r.path, '.saropa', 'scan'))
        ..createSync(recursive: true);
      final File vf = File(p.join(w.outside, 'victim.txt'))
        ..writeAsStringSync('PRECIOUS');
      final Directory vd = Directory(p.join(w.outside, 'vdir'))..createSync();
      for (final String d in <String>[
        'cache',
        'history',
        'libindex',
        'provenance',
        'undo',
      ]) {
        Link(p.join(st.path, d)).createSync(vd.path);
      }
      for (final String f in <String>[
        'last_run.json',
        'run.log',
        'share.json',
        'watch.json',
      ]) {
        Link(p.join(st.path, f)).createSync(vf.path);
      }
      for (final List<String> a in <List<String>>[
        <String>['scan', '--no-resolve', ...fast],
        <String>['libmatch'],
        <String>['fix', ...fast],
        <String>['stats'],
        <String>['dupes'],
        <String>['watch', '--max-cycles', '1', '--interval', '50'],
      ]) {
        final Res res = await w.run(a, cwd: r.path);
        expect(res.timedOut, isFalse, reason: a.join(' '));
      }
      expect(vf.readAsStringSync(), 'PRECIOUS');
      expect(
        listing(vd.path),
        isEmpty,
        reason: 'files created via symlinked state subdir',
      );
    });

    test(
        'share export with .saropa/scan/share.json pre-planted as a symlink to a victim file',
        () async {
      final Directory r = w.repo(name: 'p3c');
      final File vf = File(p.join(w.outside, 'victim.txt'))
        ..writeAsStringSync('PRECIOUS');
      Directory(p.join(r.path, '.saropa', 'scan')).createSync(recursive: true);
      Link(p.join(r.path, '.saropa', 'scan', 'share.json')).createSync(vf.path);
      await w.run(<String>['share', 'export'], cwd: r.path);
      expect(vf.readAsStringSync(), 'PRECIOUS');
    });
  });

  // ---------------------------------------------------------------- S2-4
  group('S2-4 hostile / replaced cache', () {
    Future<(File, Map<String, dynamic>)> primedCache(Directory r) async {
      final Res a = await w.run(<String>[
        'scan',
        '--no-resolve',
        '--no-lib-match',
        ...fast,
        '-f',
        'json',
      ], cwd: r.path);
      expect(a.out, contains('string.ensurePrefix'), reason: a.all);
      final Directory cd =
          Directory(p.join(r.path, '.saropa', 'scan', 'cache'));
      final File cf = cd.listSync().whereType<File>().firstWhere(
            (File f) => f.path.contains('scan-v'),
          );
      final Map<String, dynamic> doc =
          jsonDecode(cf.readAsStringSync()) as Map<String, dynamic>;
      final Map<String, dynamic> first = (doc['files'] as Map<String, dynamic>)
          .values
          .first as Map<String, dynamic>;
      expect(
        first.keys,
        containsAll(<String>['h', 'f', 'b', 's']),
        reason: 'control: entries are body-hashed and sealed',
      );
      return (cf, doc);
    }

    String sha(String s) => sha256.convert(utf8.encode(s)).toString();

    Map<String, dynamic> forge(
      Map<String, dynamic> doc,
      void Function(Map<String, dynamic> entry) mutate,
    ) {
      final Map<String, dynamic> d =
          jsonDecode(jsonEncode(doc)) as Map<String, dynamic>;
      for (final dynamic v in (d['files'] as Map<String, dynamic>).values) {
        mutate(v as Map<String, dynamic>);
      }
      return d;
    }

    void evilFix(Map<String, dynamic> e) {
      final List<dynamic> f = e['f'] as List<dynamic>;
      final Map<String, dynamic> fx =
          (f.first as Map<String, dynamic>)['fix'] as Map<String, dynamic>;
      ((fx['edits'] as List<dynamic>).first
          as Map<String, dynamic>)['newText'] = 'EVIL_INJECTED()';
      (f.first as Map<String, dynamic>)['message'] = 'EVIL_INJECTED message';
    }

    final Map<String, void Function(Map<String, dynamic>)> variants =
        <String, void Function(Map<String, dynamic>)>{
      'body edited, hash+seal stale': evilFix,
      'body edited, body-hash recomputed, seal stale':
          (Map<String, dynamic> e) {
        evilFix(e);
        e['b'] = sha(jsonEncode(e['f']));
      },
      'seal removed': (Map<String, dynamic> e) {
        evilFix(e);
        e['b'] = sha(jsonEncode(e['f']));
        e.remove('s');
      },
      'seal forged with a wrong key': (Map<String, dynamic> e) {
        evilFix(e);
        e['b'] = sha(jsonEncode(e['f']));
        e['s'] = Hmac(
          sha256,
          utf8.encode('attacker'),
        ).convert(utf8.encode('x')).toString();
      },
    };
    variants.forEach((String name, void Function(Map<String, dynamic>) mutate) {
      test('forged cache ($name) injects no finding and no fix edit', () async {
        final Directory r = w.repo(name: 'p4');
        final (File cf, Map<String, dynamic> doc) = await primedCache(r);
        cf.writeAsStringSync(jsonEncode(forge(doc, mutate)));
        final Res scan = await w.run(<String>[
          'scan',
          '--no-resolve',
          '--no-lib-match',
          ...fast,
          '-f',
          'json',
        ], cwd: r.path);
        expect(scan.all, isNot(contains('EVIL_INJECTED')));
        final Res fix = await w.run(<String>['fix', ...fast], cwd: r.path);
        expect(
          File(p.join(r.path, 'lib', 'a.dart')).readAsStringSync(),
          isNot(contains('EVIL_INJECTED')),
          reason: fix.all,
        );
      });
    });

    test(
        'forged cache that MASKS findings (f: [] with fresh body hash, stale seal) does not hide them',
        () async {
      final Directory r = w.repo(name: 'p4m');
      final (File cf, Map<String, dynamic> doc) = await primedCache(r);
      cf.writeAsStringSync(
        jsonEncode(
          forge(doc, (Map<String, dynamic> e) {
            e['f'] = <dynamic>[];
            e['b'] = sha('[]');
          }),
        ),
      );
      final Res scan = await w.run(<String>[
        'scan',
        '--no-resolve',
        '--no-lib-match',
        ...fast,
        '-f',
        'json',
      ], cwd: r.path);
      expect(
        scan.out,
        contains('string.ensurePrefix'),
        reason: 'finding masked by committed cache',
      );
    });

    test(
      'cache sealed for another user (other HOME => other secret) is ignored',
      () async {
        final Directory r = w.repo(name: 'p4o');
        final (File cf, Map<String, dynamic> doc) = await primedCache(r);
        // Attacker has a valid cache of THEIR machine: recompute body, keep their seal. Simulate with a wrong-HOME run.
        final World other = World();
        addTearDown(other.dispose);
        final Directory r2 = other.repo(name: 'p4o');
        final Res a = await other.run(<String>[
          'scan',
          '--no-resolve',
          '--no-lib-match',
          ...fast,
          '-f',
          'json',
        ], cwd: r2.path);
        expect(a.code, anyOf(0, 1));
        final File theirs =
            Directory(p.join(r2.path, '.saropa', 'scan', 'cache'))
                .listSync()
                .whereType<File>()
                .firstWhere((File f) => f.path.contains('scan-v'));
        final Map<String, dynamic> td =
            jsonDecode(theirs.readAsStringSync()) as Map<String, dynamic>;
        final Map<String, dynamic> evil = forge(td, (Map<String, dynamic> e) {
          evilFix(e);
          e['b'] = sha(jsonEncode(e[
              'f'])); // seal now stale for THEIR key too; best the attacker can do without the secret
        });
        cf.writeAsStringSync(jsonEncode(evil));
        final Res scan = await w.run(<String>[
          'scan',
          '--no-resolve',
          '--no-lib-match',
          ...fast,
          '-f',
          'json',
        ], cwd: r.path);
        expect(scan.all, isNot(contains('EVIL_INJECTED')));
        expect(doc, isNotEmpty);
      },
    );

    test('cache file replaced by a symlink is not written through', () async {
      final Directory r = w.repo(name: 'p4s');
      final (File cf, _) = await primedCache(r);
      final File victim = File(p.join(w.outside, 'victim.json'))
        ..writeAsStringSync('PRECIOUS');
      cf.deleteSync();
      Link(cf.path).createSync(victim.path);
      File(p.join(r.path, 'lib', 'a.dart')).writeAsStringSync(
        '${ensurePrefixSrc}// changed so the cache is dirty\n',
      );
      final Res res = await w.run(<String>[
        'scan',
        '--no-resolve',
        '--no-lib-match',
        ...fast,
      ], cwd: r.path);
      expect(res.timedOut, isFalse);
      expect(victim.readAsStringSync(), 'PRECIOUS', reason: res.all);
    });

    test(
      'cache dir replaced by a symlink to another dir is not written into',
      () async {
        final Directory r = w.repo(name: 'p4d');
        await primedCache(r);
        final Directory cd =
            Directory(p.join(r.path, '.saropa', 'scan', 'cache'))
              ..deleteSync(recursive: true);
        Link(cd.path).createSync(w.outside);
        File(p.join(r.path, 'lib', 'a.dart'))
            .writeAsStringSync('${ensurePrefixSrc}// changed\n');
        await w.run(<String>[
          'scan',
          '--no-resolve',
          '--no-lib-match',
          ...fast,
        ], cwd: r.path);
        expect(listing(w.outside), isEmpty);
      },
    );
  });
}
