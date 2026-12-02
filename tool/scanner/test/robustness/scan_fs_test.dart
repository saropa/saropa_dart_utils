// File-system level robustness: discovery, globs, bad files, determinism,
// scan -> fix round trips.
@Tags(['slow', 'exec'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/fix/fix_runner.dart';
import 'package:test/test.dart';

import 'helpers.dart';

bool get isRoot =>
    Platform.isLinux &&
    Process.runSync('id', ['-u']).stdout.toString().trim() == '0';

/// True when `chmod 000` really blocks reads here (false as root / on some filesystems).
/// `run_skipped: true` (-P all) ignores `skip:`, so tests must probe in their body.
bool permissionsEnforced() {
  if (Platform.isWindows) return false;
  final t = Directory.systemTemp.createTempSync('permprobe');
  try {
    final f = File('${t.path}/f')..writeAsStringSync('x');
    Process.runSync('chmod', ['000', f.path]);
    try {
      f.readAsStringSync();
      return false;
    } on FileSystemException {
      return true;
    }
  } finally {
    Process.runSync('chmod', ['755', t.path]);
    t.deleteSync(recursive: true);
  }
}

void main() {
  late List<CatalogEntry> cat;
  late Directory d;
  setUpAll(() async => cat = await catalog());
  setUp(() => d = mkProject());
  tearDown(() {
    try {
      d.deleteSync(recursive: true);
    } on Object {
      // ignore
    }
  });

  ScanOptions opts({
    List<String> paths = const [],
    ScanConfig? config,
    int? jobs,
    bool cache = false,
  }) =>
      ScanOptions(
        root: d.path,
        paths: paths,
        config: config ?? const ScanConfig(),
        jobs: jobs,
        useCache: cache,
        useGitignore: false,
      );

  group('bad files do not break the scan', () {
    test(
      'syntax-error file: no crash, other files still scanned and found',
      () {
        writeFile(d, 'lib/bad.dart', 'class { void ( {{{ \$\$ $hit');
        writeFile(d, 'lib/good.dart', hitFn);
        final r = runScan(opts(), cat);
        expect(r.findings.where((f) => f.file == 'lib/good.dart'), isNotEmpty);
        expect(r.filesScanned, 2);
      },
    );

    test('syntax error is reported to the user (errors list or finding)', () {
      writeFile(d, 'lib/bad.dart', 'void f( {\n$hit;\n');
      final r = runScan(opts(), cat);
      expect(
        r.errors.any((e) => e.contains('bad.dart')),
        isTrue,
        reason: 'silently ignoring unparsable files hides them from the user',
      );
    });

    test('empty, whitespace-only and BOM-only files', () {
      writeFile(d, 'lib/e0.dart', '');
      writeFile(d, 'lib/e1.dart', '  \n\n');
      writeFile(d, 'lib/e2.dart', <int>[0xEF, 0xBB, 0xBF]);
      writeFile(d, 'lib/good.dart', hitFn);
      final r = runScan(opts(), cat);
      expect(r.errors, isEmpty);
      expect(r.findings.length, 1);
    });

    test('non-UTF8 file: error reported, others still scanned', () {
      writeFile(d, 'lib/latin1.dart', <int>[
        ...utf8.encode("// "),
        0xE9,
        0xFF,
        0xFE,
        ...utf8.encode('\n$hitFn'),
      ]);
      writeFile(d, 'lib/good.dart', hitFn);
      final r = runScan(opts(), cat);
      expect(r.errors.single, contains('latin1.dart'));
      expect(r.findings.single.file, 'lib/good.dart');
    });

    test('UTF-16 encoded file (BOM FF FE): error, not crash', () {
      final u16 = <int>[0xFF, 0xFE];
      for (final c in hitFn.codeUnits) {
        u16
          ..add(c & 0xFF)
          ..add(c >> 8);
      }
      writeFile(d, 'lib/u16.dart', u16);
      writeFile(d, 'lib/good.dart', hitFn);
      final r = runScan(opts(), cat);
      expect(r.errors.length, 1);
      expect(r.findings.single.file, 'lib/good.dart');
    });

    test(
        'deep binary chain (StackOverflowError) in one file does not abort the whole scan',
        () {
      writeFile(
        d,
        'lib/deep.dart',
        'var x = ${List.filled(60000, 'a').join(' + ')};',
      );
      writeFile(d, 'lib/good.dart', hitFn);
      ScanResult? r;
      Object? err;
      try {
        r = runScan(opts(), cat);
      } on Object catch (e) {
        err = e;
      }
      expect(
        err,
        isNull,
        reason: 'a pathological file must be isolated, got $err',
      );
      expect(r!.findings.where((f) => f.file == 'lib/good.dart'), isNotEmpty);
    });

    test(
      'directory named x.dart and dangling symlink named y.dart are ignored',
      () {
        Directory(p.join(d.path, 'lib', 'x.dart')).createSync(recursive: true);
        Link(p.join(d.path, 'lib', 'y.dart'))
            .createSync(p.join(d.path, 'nope.dart'));
        writeFile(d, 'lib/good.dart', hitFn);
        final r = runScan(opts(), cat);
        expect(r.findings.length, 1);
      },
    );

    test('symlink loop does not hang discovery', () {
      Directory(p.join(d.path, 'lib', 'a')).createSync(recursive: true);
      Link(p.join(d.path, 'lib', 'a', 'loop'))
          .createSync(p.join(d.path, 'lib'));
      writeFile(d, 'lib/a/good.dart', hitFn);
      final r = runScan(opts(), cat);
      expect(r.findings.length, 1);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('symlinked .dart file is scanned', () {
      writeFile(d, 'real/good.dart', hitFn);
      Directory(p.join(d.path, 'lib')).createSync();
      Link(p.join(d.path, 'lib', 'link.dart'))
          .createSync(p.join(d.path, 'real', 'good.dart'));
      final files = discoverFiles(opts(), []);
      expect(files, contains('lib/link.dart'));
    });

    test(
      'unreadable file is an error, not a crash',
      () {
        if (!permissionsEnforced()) {
          markTestSkipped('chmod 000 does not block reads here (root)');
          return;
        }
        final f = writeFile(d, 'lib/secret.dart', hitFn);
        writeFile(d, 'lib/good.dart', hitFn);
        Process.runSync('chmod', ['000', f.path]);
        final r = runScan(opts(), cat);
        Process.runSync('chmod', ['644', f.path]);
        expect(r.findings.any((x) => x.file == 'lib/good.dart'), isTrue);
        expect(r.errors.length, 1);
      },
      skip: isRoot ? 'running as root: chmod 000 does not block reads' : false,
    );

    test('very long single line file (1MB of short words)', () {
      writeFile(d, 'lib/long.dart', '// ${'x ' * 500000}\n$hitFn');
      final r = runScan(opts(), cat);
      expect(r.findings.single.range.startLine, 2);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test(
        'file with a long unbroken identifier-char run (embedded base64 asset, 300KB) scans in linear-ish time',
        () {
      writeFile(d, 'lib/asset.dart', "const b64 = '${'A' * 300000}';\n$hitFn");
      final sw = Stopwatch()..start();
      final r = runScan(opts(), cat);
      expect(r.findings.single.range.startLine, 2);
      expect(sw.elapsed.inSeconds, lessThan(10));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('path with spaces / unicode / dollar / brackets', () {
      writeFile(d, 'lib/sp ace/é\u{1F600} \$[x].dart', hitFn);
      final r = runScan(opts(), cat);
      expect(r.findings.single.file, 'lib/sp ace/é\u{1F600} \$[x].dart');
    });
  });

  group('glob / exclude edge cases', () {
    List<String> found(List<String> excludes, {List<String> files = const []}) {
      for (final f in files) {
        writeFile(d, f, hitFn);
      }
      final cfg = ScanConfig(exclude: excludes, lowPriorityMode: 'normal');
      return discoverFiles(opts(config: cfg), []);
    }

    const tree = [
      'lib/a.dart',
      'lib/gen/b.dart',
      'lib/gen/deep/c.dart',
      'lib/generator.dart',
      'build/d.dart',
      'lib/build/e.dart',
      'x.dart',
      '.hidden/h.dart',
      'lib/.dot.dart',
    ];

    test('no excludes: everything incl. dot dirs found', () {
      expect(found([], files: tree), unorderedEquals(tree));
    });
    test('dir glob forms all prune the same set', () {
      for (final g in [
        'lib/gen',
        'lib/gen/',
        'lib/gen/**',
        './lib/gen/**',
        r'lib\gen\**',
        '**/gen/**',
      ]) {
        final tmp = mkProject('g');
        d = tmp;
        final r = found([g], files: tree);
        expect(r, isNot(contains('lib/gen/b.dart')), reason: g);
        expect(
          r,
          contains('lib/generator.dart'),
          reason: 'prefix must not eat lib/generator.dart for $g',
        );
        expect(r, contains('lib/a.dart'), reason: g);
      }
    });
    test('** forms', () {
      final r = found(['**/*.dart'], files: tree);
      expect(
        r,
        isEmpty,
        reason: '**/*.dart excludes root-level and nested files alike',
      );
    });
    test('single * does not cross directories', () {
      final r = found(['lib/*.dart'], files: tree);
      expect(r, contains('lib/gen/b.dart'));
      expect(r, isNot(contains('lib/a.dart')));
    });
    test('dotfile / dot dir patterns', () {
      expect(
        found(['.hidden/**'], files: tree),
        isNot(contains('.hidden/h.dart')),
      );
      expect(
        found(['**/.dot.dart'], files: tree),
        isNot(contains('lib/.dot.dart')),
      );
    });
    test('regex metacharacters in glob are literal', () {
      final r = found([
        'lib/a+.dart',
        'l(ib)/**',
        'lib/[ab].dart',
        'lib/a|x.dart',
      ], files: tree);
      expect(r, contains('lib/a.dart'));
    });
    test('empty and whitespace globs are ignored, not match-all', () {
      expect(found(['', '  ', './'], files: tree), unorderedEquals(tree));
    });
    test('GlobSet and matchesAny agree on the same globs', () {
      for (final g in [
        'lib/ge?',
        'lib/ge?/',
        'lib/ge?/**',
        'lib/g*',
        'lib/gen',
        '**/gen/**',
        'lib/gen/',
        'lib/*/b.dart',
      ]) {
        for (final path in [
          'lib/gen/b.dart',
          'lib/gen/deep/c.dart',
          'lib/generator.dart',
          'lib/a.dart',
          'lib/gen',
        ]) {
          expect(
            GlobSet([g]).matches(path),
            matchesAny(path, [g]),
            reason: 'glob `$g` path `$path`',
          );
        }
      }
    });
    test(
      'exclude of a path given explicitly on the command line is honoured',
      () {
        writeFile(d, 'lib/gen/b.dart', hitFn);
        final cfg = ScanConfig(exclude: const ['lib/gen/**']);
        final r = discoverFiles(
          opts(paths: ['lib/gen/b.dart'], config: cfg),
          [],
        );
        expect(r, isEmpty);
      },
    );
    test('paths outside root and missing paths are reported/ignored', () {
      final other = mkTmp('outside');
      writeFile(other, 'o.dart', hitFn);
      final errs = <String>[];
      final r = discoverFiles(
        opts(paths: [other.path, 'does/not/exist.dart']),
        errs,
      );
      expect(r, isEmpty);
      expect(errs.any((e) => e.contains('exist.dart')), isTrue);
      other.deleteSync(recursive: true);
    });
    test(
      'lowPriority skip mode: tests dir skipped; `test` substring dirs are not',
      () {
        writeFile(d, 'test/a_test.dart', hitFn);
        writeFile(d, 'lib/latest/a.dart', hitFn);
        writeFile(d, 'lib/contest.dart', hitFn);
        final r = discoverFiles(
          opts(config: const ScanConfig(lowPriorityMode: 'skip')),
          [],
        );
        expect(r, unorderedEquals(['lib/latest/a.dart', 'lib/contest.dart']));
      },
    );
    test('.gitignore with CRLF, negation, anchored dir rules', () {
      writeFile(
        d,
        '.gitignore',
        'gen/\r\n!gen/keep.dart\r\n/top.dart\r\n*.tmp.dart\r\n',
      );
      for (final f in [
        'gen/a.dart',
        'gen/keep.dart',
        'top.dart',
        'lib/top.dart',
        'lib/x.tmp.dart',
        'lib/ok.dart',
      ]) {
        writeFile(d, f, hitFn);
      }
      final r = discoverFiles(
        ScanOptions(
          root: d.path,
          config: const ScanConfig(lowPriorityMode: 'normal'),
          useGitignore: true,
        ),
        [],
      );
      expect(
        r,
        unorderedEquals(['lib/top.dart', 'lib/ok.dart']),
        reason:
            'git: a re-included file inside an ignored directory stays ignored',
      );
    });
  });

  group('determinism', () {
    void populate(int n) {
      for (var i = n - 1; i >= 0; i--) {
        writeFile(
          d,
          'lib/m${i % 7}/f$i.dart',
          '${'int v$i = $i;\n' * (i % 5)}${i % 3 == 0 ? hitFn : "String g$i(String? a) => a ?? '';\n$hitFn"}',
        );
      }
    }

    String sig(ScanResult r) =>
        '${findingsJson(r.findings)}|${r.filesScanned}|${r.errors.join(",")}';

    test('runScan twice => byte-identical JSON', () {
      populate(80);
      final a = findingsJson(runScan(opts(), cat).findings);
      final b = findingsJson(runScan(opts(), cat).findings);
      expect(b, a);
    });

    test(
      'runScanAsync jobs=1,2,4,8 and cache on/off identical to runScan',
      () async {
        populate(100);
        final base = sig(runScan(opts(), cat));
        for (final jobs in [1, 2, 4, 8]) {
          final r = await runScanAsync(opts(jobs: jobs), cat);
          expect(sig(r), base, reason: 'jobs=$jobs');
        }
        for (var round = 0; round < 2; round++) {
          final r = await runScanAsync(opts(jobs: 4, cache: true), cat);
          expect(sig(r), base, reason: 'cache round $round');
        }
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test('async scan with errors in the mix: error order is stable', () async {
      populate(60);
      for (var i = 0; i < 5; i++) {
        writeFile(d, 'lib/bad$i.dart', <int>[0xFF, 0xFE, i]);
      }
      final a = await runScanAsync(opts(jobs: 4), cat);
      final b = await runScanAsync(opts(jobs: 2), cat);
      expect(a.errors, b.errors);
      expect(sig(a), sig(b));
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('CLI json output identical across runs (modulo nothing)', () async {
      populate(40);
      Future<String> run() async {
        final out = StringBuffer(), err = StringBuffer();
        await runCli(
          ['scan', d.path, '--format', 'json', '--no-log'],
          out: out,
          err: err,
        );
        return out.toString();
      }

      final a = await run();
      expect(await run(), a);
      expect(jsonDecode(a)['findings'], isNotEmpty);
    });

    test('file creation order / names do not change output order', () {
      populate(30);
      final a = findingsJson(runScan(opts(), cat).findings);
      final e = mkProject('b');
      for (final f in Directory(
        d.path,
      ).listSync(recursive: true).whereType<File>().toList().reversed) {
        if (f.path.endsWith('.dart'))
          writeFile(e, p.relative(f.path, from: d.path), f.readAsBytesSync());
      }
      final b = findingsJson(
        runScan(
          ScanOptions(root: e.path, useCache: false, useGitignore: false),
          cat,
        ).findings,
      );
      expect(b, a);
      e.deleteSync(recursive: true);
    });

    test(
        'findings in one file are sorted by position; fingerprint stable under line shifts',
        () {
      writeFile(d, 'lib/a.dart', '$hitFn\n$hitFn');
      final f1 = runScan(opts(), cat).findings;
      writeFile(d, 'lib/a.dart', '// new\n\n$hitFn\n$hitFn');
      final f2 = runScan(opts(), cat).findings;
      expect(f2.map((f) => f.fingerprint), f1.map((f) => f.fingerprint));
      expect(f1.first.range.startLine, lessThan(f1.last.range.startLine));
    });

    test(
      'baseline: second distinct occurrence in same file is not hidden by the first',
      () {
        writeFile(d, 'lib/a.dart', 'String c(String s) => $hit;\n');
        final base = p.join(d.path, 'base.json');
        writeBaseline(base, runScan(opts(), cat).findings);
        writeFile(
          d,
          'lib/a.dart',
          'String c(String s) => $hit;\nString e(String s) => $hit;\n',
        );
        final r = runScan(
          ScanOptions(
            root: d.path,
            baselinePath: base,
            useGitignore: false,
            useCache: false,
          ),
          cat,
        );
        expect(
          r.findings.length,
          1,
          reason: 'a NEW duplicate of baselined code must be reported',
        );
      },
      skip: bug(
        'BUG(low): fingerprint = rule|file|hash(normalized text) so identical new occurrences in a baselined file are suppressed',
      ),
    );
  });

  group('scan -> fix round trips', () {
    Future<FixResult> fix(
      List<Finding> fs, {
      String safety = 'review',
      bool dry = false,
    }) =>
        FixRunner().run(
          root: d.path,
          findings: [for (final f in fs) f.toJson()],
          maxSafety: safety,
          dryRun: dry,
        );

    String rd(String rel) => File(p.join(d.path, rel)).readAsStringSync();

    test(
        'LF / CRLF / mixed files fixed byte-faithfully; rescan is clean; second fix is a no-op',
        () async {
      final variants = {
        'lf': '$hitFn\nint z = 1;\n$hitFn',
        'crlf': '$hitFn\nint z = 1;\n$hitFn'.replaceAll('\n', '\r\n'),
        'mixed': 'int a = 1;\r\n$hitFn\nint z = 1;\r\n$hitFn',
      };
      variants.forEach((k, v) => writeFile(d, 'lib/$k.dart', v));
      final fs = runScan(opts(), cat).findings;
      expect(fs.length, 6);
      final r = await fix(fs);
      expect(
        r.appliedCount,
        6,
        reason: r.skipped.map((s) => s.reason).join('; '),
      );
      expect(
        rd('lib/crlf.dart').contains(RegExp(r'(?<!\r)\n')),
        isFalse,
        reason: 'bare LF introduced in CRLF file',
      );
      expect(rd('lib/lf.dart').contains('\r'), isFalse);
      expect(runScan(opts(), cat).findings, isEmpty);
      final again = await fix(fs);
      expect(again.appliedCount, 0);
    });

    test('BOM file: finding on first line is fixable', () async {
      writeFile(d, 'lib/bom.dart', <int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode(hitFn),
      ]);
      final fs = runScan(opts(), cat).findings;
      final r = await fix(fs);
      expect(
        r.appliedCount,
        1,
        reason:
            'skipped: ${r.skipped.map((s) => s.reason)}; scanner col=${fs.single.range.startCol}',
      );
      final bytes = File(p.join(d.path, 'lib/bom.dart')).readAsBytesSync();
      expect(bytes.take(3), [0xEF, 0xBB, 0xBF]);
      expect(utf8.decode(bytes.skip(3).toList()), contains('s.capitalize()'));
    });

    test('BOM file: finding on first line has same column as without BOM', () {
      writeFile(d, 'lib/bom.dart', <int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode(hitFn),
      ]);
      writeFile(d, 'lib/nobom.dart', hitFn);
      final fs = runScan(opts(), cat).findings;
      expect(fs.map((f) => f.range.startCol).toSet().length, 1);
    });

    test(
        'file modified between scan and fix: stale edits skipped, file not corrupted',
        () async {
      writeFile(d, 'lib/a.dart', hitFn);
      final fs = runScan(opts(), cat).findings;
      final changed =
          '// header added after scan\n// another\nint q = 1;\n${hitFn.replaceAll('s[0]', 'z[0]')}';
      writeFile(d, 'lib/a.dart', changed);
      final r = await fix(fs);
      expect(r.appliedCount, 0);
      expect(rd('lib/a.dart'), changed);
    });

    test(
      'file modified so that the range still exists but text differs',
      () async {
        writeFile(d, 'lib/a.dart', hitFn);
        final fs = runScan(opts(), cat).findings;
        // same length replacement of the expression
        final changed = hitFn.replaceAll(
          's[0].toUpperCase()',
          's[0].toLowerCase()',
        );
        writeFile(d, 'lib/a.dart', changed);
        final r = await fix(fs);
        expect(
          r.appliedCount,
          0,
          reason: 'must not rewrite code that no longer matches the finding',
        );
        expect(rd('lib/a.dart'), changed);
      },
    );

    test('file deleted between scan and fix', () async {
      final f = writeFile(d, 'lib/a.dart', hitFn);
      final fs = runScan(opts(), cat).findings;
      f.deleteSync();
      final r = await fix(fs);
      expect(r.appliedCount, 0);
    });

    test(
      'read-only file: reported/skipped without corrupting, others fixed',
      () async {
        if (!permissionsEnforced()) {
          markTestSkipped('permission bits are not enforced here (root)');
          return;
        }
        final ro = writeFile(d, 'lib/ro.dart', hitFn);
        writeFile(d, 'lib/rw.dart', hitFn);
        final fs = runScan(opts(), cat).findings;
        Process.runSync('chmod', ['444', ro.path]);
        Process.runSync('chmod', ['555', p.join(d.path, 'lib')]);
        FixResult? r;
        Object? err;
        try {
          r = await fix(fs);
        } on Object catch (e) {
          err = e;
        } finally {
          Process.runSync('chmod', ['755', p.join(d.path, 'lib')]);
          Process.runSync('chmod', ['644', ro.path]);
        }
        expect(
          err,
          isNull,
          reason: 'fix must not throw on a read-only file: $err',
        );
        expect(rd('lib/ro.dart'), hitFn);
        expect(
          r!.appliedCount,
          0,
          reason: 'lib dir read-only blocks temp-file+rename for both',
        );
      },
      skip: isRoot ? 'running as root: permission bits ignored' : false,
    );

    test('non-UTF8 target file at fix time is skipped', () async {
      writeFile(d, 'lib/a.dart', hitFn);
      final fs = runScan(opts(), cat).findings;
      writeFile(d, 'lib/a.dart', <int>[0xFF, 0xFE, 0x00]);
      final r = await fix(fs);
      expect(r.appliedCount, 0);
      expect(File(p.join(d.path, 'lib/a.dart')).readAsBytesSync(), <int>[
        0xFF,
        0xFE,
        0x00,
      ]);
    });

    test(
        'fixes proposed across all scanner rules keep files syntactically valid (contexts without known paren bugs)',
        () async {
      final rnd = _R(1234);
      final src = StringBuffer();
      for (var i = 0; i < 300; i++) {
        src.writeln(rnd.snippet(i));
      }
      writeFile(d, 'lib/fuzz.dart', src.toString());
      final before = src.toString();
      expect(parsesClean(before), isTrue);
      final fs = runScan(opts(), cat).findings;
      expect(fs.length, greaterThan(100));
      final r = await fix(fs);
      final after = rd('lib/fuzz.dart');
      expect(
        parsesClean(after),
        isTrue,
        reason: 'fix corrupted syntax (applied ${r.appliedCount})',
      );
      expect(
        runScan(
          opts(),
          cat,
        ).findings.where((f) => f.fix != null && f.fix!.safety == 'safe'),
        isEmpty,
      );
    });

    test(
        'proposed fix text keeps code valid (fuzz incl. parenthesised receivers, fixed seed)',
        () {
      final rnd = _R(99, parens: true);
      final src = StringBuffer();
      for (var i = 0; i < 200; i++) {
        src.writeln(rnd.snippet(i));
      }
      writeFile(d, 'lib/fuzz.dart', src.toString());
      expect(parsesClean(src.toString()), isTrue);
      final fs = runScan(opts(), cat).findings;
      final bad = <String>[];
      for (final f in fs) {
        final out = applyFixes(src.toString(), [f]);
        if (!parsesClean(out)) bad.add('${f.ruleId} @${f.range}: ${f.snippet}');
      }
      expect(bad, isEmpty);
    });

    test(
        'one invalid fix must not roll back the other valid fixes of the same file',
        () async {
      writeFile(d, 'lib/a.dart', "String f(String? a) => (a) ?? '';\n$hitFn");
      final fs = runScan(opts(), cat).findings;
      // The matcher no longer proposes the unbalanced `(a) ?? ''` range; the
      // runner-level rollback is covered by test/bugsweep (explicit bad edit).
      expect(fs.length, greaterThanOrEqualTo(1));
      final r = await fix(fs);
      expect(
        r.appliedCount,
        greaterThanOrEqualTo(1),
        reason: r.skipped.map((s) => s.reason).join('; '),
      );
      expect(rd('lib/a.dart'), contains('s.capitalize()'));
    });
  });
}

/// Deterministic generator of top-level snippets that each trigger a rule.
class _R {
  _R(int seed, {this.parens = false}) : _r = _Rand(seed);
  final bool parens;
  final _Rand _r;

  String snippet(int i) {
    String w(String e) => parens && _r.next(3) == 0 ? '($e)' : e;
    switch (_r.next(10)) {
      case 0:
        return 'String c$i(String s) => ${w('s[0].toUpperCase()')} + s.substring(1);';
      case 1:
        return "String o$i(String? s) => ${w(r's')} ?? '';";
      case 2:
        return 'bool n$i(List<int> l) => !l.any((e) => e > $i);';
      case 3:
        return 'int w$i(List<int> l) => l.where((e) => e > $i).length;';
      case 4:
        return 'bool t$i(String a, String b) => a.toLowerCase().contains(b.toLowerCase());';
      case 5:
        return 'bool d$i(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;';
      case 6:
        return 'void p$i(List<int> o, int? v) { if (v != null) o.add(v); }';
      case 7:
        return 'int? l$i(List<int> a) => a.isNotEmpty ? a.last : null;';
      case 8:
        return 'num k$i(num x) => x < 0 ? 0 : x;';
      default:
        return 'String e$i(String a, String b) => a.endsWith(b) ? a : a + b;';
    }
  }
}

/// Tiny LCG so tests do not depend on dart:math's implementation.
class _Rand {
  _Rand(this._s);
  int _s;
  int next(int n) {
    _s = (_s * 1103515245 + 12345) & 0x7fffffff;
    return (_s >> 8) % n;
  }
}
