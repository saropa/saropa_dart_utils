@Tags(['slow', 'exec'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

late Directory proj;
late List<CatalogEntry> catalog;

const String _hit = '''
bool f(String? s) => s == null || s.isEmpty;
String cap(String s) {
  return s[0].toUpperCase() + s.substring(1);
}
''';
const String _miss = 'int add(int a, int b) => a + b;\n';

void put(String rel, String text) {
  final f = File(p.join(proj.path, rel));
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(text);
}

Future<(int, String, String)> cli(
  List<String> args, {
  CancelToken? cancel,
}) async {
  final o = StringBuffer();
  final e = StringBuffer();
  final code = await runCli(args, out: o, err: e, cancel: cancel);
  return (code, o.toString(), e.toString());
}

/// Every stderr line must be a JSON object with a known `event`; governor events
/// (`lock`, `throttle`: single-flight lock / resource throttle) are valid but are
/// not part of the start..done progress stream the callers assert on.
List<Map<String, dynamic>> events(String stderrText) {
  const known = {'start', 'progress', 'done', 'error', 'lock', 'throttle'};
  final all = [
    for (final l in const LineSplitter().convert(stderrText))
      if (l.trim().isNotEmpty) jsonDecode(l) as Map<String, dynamic>,
  ];
  for (final e in all) {
    expect(known, contains(e['event']), reason: 'unknown progress event: $e');
  }
  return [
    for (final e in all)
      if (e['event'] != 'lock' && e['event'] != 'throttle') e,
  ];
}

Future<ScanResult> scan({
  int? jobs,
  bool cache = true,
  bool gitignore = true,
  ScanConfig config = const ScanConfig(),
  ProgressReporter? progress,
  CancelToken? cancel,
}) =>
    runScanAsync(
      ScanOptions(
        root: proj.path,
        config: config,
        jobs: jobs,
        useCache: cache,
        useGitignore: gitignore,
        progress: progress,
        cancel: cancel,
      ),
      catalog,
    );

String sig(ScanResult r) =>
    jsonEncode([for (final f in r.findings) f.toJson()]);

void main() {
  setUpAll(() async {
    catalog = loadCatalog(await defaultCatalogDir());
  });
  setUp(() {
    proj = Directory.systemTemp.createTempSync('largeproj');
    put('pubspec.yaml', 'name: demo\n');
  });
  tearDown(() => proj.deleteSync(recursive: true));

  group('excludes and gitignore', () {
    setUp(() {
      put('lib/a.dart', _hit);
      put('lib/gen/b.dart', _hit);
      put('lib/ignored/c.dart', _hit);
      put('lib/keep.g.dart', _hit);
      put(
        '.gitignore',
        '# comment\nignored/\n*.tmp.dart\n!lib/ignored/c.dart\n',
      );
      put('lib/x.tmp.dart', _hit);
      put('lib/ignored/d.dart', _hit);
    });

    List<String> files({
      bool gitignore = true,
      List<String> extra = const [],
    }) =>
        discoverFiles(
          ScanOptions(
            root: proj.path,
            useGitignore: gitignore,
            config: ScanConfig(exclude: [...defaultExcludes, ...extra]),
          ),
          <String>[],
        );

    test(
        'gitignore is honoured by default (dir rule wins over re-include inside it)',
        () {
      expect(files(), ['lib/a.dart', 'lib/gen/b.dart']);
    });
    test('--no-gitignore scans them', () {
      expect(
        files(gitignore: false),
        containsAll(['lib/x.tmp.dart', 'lib/ignored/d.dart']),
      );
    });
    test('extra exclude globs', () {
      expect(files(extra: ['lib/gen/**']), ['lib/a.dart']);
      expect(files(extra: ['**/b.dart']), ['lib/a.dart']);
    });
    test('negation re-includes a file when its dir is not ignored', () {
      put('.gitignore', '*.dart\n!lib/a.dart\n');
      expect(files(), ['lib/a.dart']);
    });
    test('CLI --exclude and --exclude-from', () async {
      final list = File(p.join(proj.path, 'ex.txt'))
        ..writeAsStringSync('# c\n\nlib/gen/**\n');
      final r = await cli([
        'scan',
        proj.path,
        '--no-log',
        '--format',
        'json',
        '--exclude-from',
        list.path,
        '--exclude',
        'lib/a.dart',
      ]);
      final doc = jsonDecode(r.$2) as Map<String, dynamic>;
      expect(
        (doc['findings'] as List).where(
          (f) => (f as Map)['file'] == 'lib/gen/b.dart',
        ),
        isEmpty,
      );
      expect(
        (doc['findings'] as List).where(
          (f) => (f as Map)['file'] == 'lib/a.dart',
        ),
        isEmpty,
      );
    });
  });

  group('exclude subcommand', () {
    const yaml = '''# my config
include:
  - lib   # sources
# keep these out
exclude:
  - "**/generated/**"   # codegen
  # nested comment
  - build_tmp/**

# severities below
severities:
  x: off
''';
    File cfg() => File(p.join(proj.path, 'saropa_scan.yaml'));

    test('list / add / remove preserve comments', () async {
      cfg().writeAsStringSync(yaml);
      var r = await cli(['exclude', 'list', '--root', proj.path, '--json']);
      expect(jsonDecode(r.$2), ['**/generated/**', 'build_tmp/**']);
      r = await cli(['exclude', 'add', 'lib/old/**', '--root', proj.path]);
      expect(r.$1, 0);
      var t = cfg().readAsStringSync();
      expect(t, contains('# my config'));
      expect(t, contains('# codegen'));
      expect(t, contains('# nested comment'));
      expect(t, contains('# severities below'));
      expect(t, contains('  - "lib/old/**"'));
      expect(t.indexOf('lib/old/**'), lessThan(t.indexOf('severities:')));
      expect(ScanConfig.load(proj.path).exclude, contains('lib/old/**'));
      // idempotent
      await cli(['exclude', 'add', 'lib/old/**', '--root', proj.path]);
      expect('lib/old/**'.allMatches(cfg().readAsStringSync()).length, 1);
      r = await cli(['exclude', 'remove', 'build_tmp/**', '--root', proj.path]);
      expect(r.$1, 0);
      t = cfg().readAsStringSync();
      expect(t, isNot(contains('build_tmp')));
      expect(t, contains('# codegen'));
      expect(
        (await cli(['exclude', 'remove', 'nope', '--root', proj.path])).$1,
        1,
      );
    });

    test('flow list, empty key and missing file', () async {
      cfg().writeAsStringSync('exclude: [a/**, "b/**"]  # why\nfailOn: none\n');
      await cli(['exclude', 'add', 'c/**', '--root', proj.path]);
      expect(
        cfg().readAsStringSync(),
        startsWith('exclude: [a/**, "b/**", "c/**"]  # why\nfailOn: none'),
      );
      await cli(['exclude', 'remove', 'a/**', '--root', proj.path]);
      expect(
        cfg().readAsStringSync(),
        startsWith('exclude: ["b/**", "c/**"]  # why'),
      );

      cfg().writeAsStringSync('include:\n  - lib\n');
      await cli(['exclude', 'add', 'x/**', '--root', proj.path]);
      expect(
        cfg().readAsStringSync(),
        'include:\n  - lib\nexclude:\n  - "x/**"\n',
      );
      await cli(['exclude', 'remove', 'x/**', '--root', proj.path]);
      expect(cfg().readAsStringSync(), contains('exclude: []'));

      cfg().deleteSync();
      await cli(['exclude', 'add', 'z/**', '--root', proj.path]);
      expect(ScanConfig.load(proj.path).exclude, contains('z/**'));
    });
  });

  group('prefilter', () {
    test('never hides a file that has findings', () async {
      final matcher = CatalogMatcher(catalog);
      for (final n in ['a.dart', 'b.dart', 'clean.dart']) {
        final src = File('test/fixtures/sample/lib/$n').readAsStringSync();
        final has = matcher.scanSource(src, n).isNotEmpty;
        if (has) expect(matcher.mayMatch(src), isTrue, reason: n);
      }
      expect(matcher.mayMatch(_miss), isFalse);
      expect(matcher.mayMatch(_hit), isTrue);
    });

    test('sound on a real code base: mayMatch==false implies no findings', () {
      final lib = Directory('../../lib');
      if (!lib.existsSync()) return;
      final matcher = CatalogMatcher(catalog);
      var checked = 0;
      var skipped = 0;
      for (final f in lib
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        final src = f.readAsStringSync();
        final may = matcher.mayMatch(src);
        if (!may) {
          skipped++;
          expect(matcher.scanSource(src, f.path), isEmpty, reason: f.path);
        }
        checked++;
      }
      // ignore: avoid_print
      print('prefilter soundness: checked=$checked skippable=$skipped');
    });

    test(
        'skips parsing for non-matching files and results equal the unfiltered path',
        () async {
      put('lib/hit.dart', _hit);
      for (var i = 0; i < 10; i++) {
        put('lib/miss$i.dart', _miss);
      }
      final r = await scan(cache: false, jobs: 1);
      expect(r.prefilteredFiles, 10);
      final sync = runScan(ScanOptions(root: proj.path), catalog);
      expect(sig(r), sig(sync));
      expect(r.findings, isNotEmpty);
    });
  });

  group('cache', () {
    setUp(() {
      for (var i = 0; i < 6; i++) {
        put('lib/h$i.dart', _hit);
        put('lib/m$i.dart', _miss);
      }
    });

    test('warm run is served from cache with identical output', () async {
      final cold = await scan(jobs: 1);
      expect(cold.cachedFiles, 0);
      expect(
        Directory(p.join(proj.path, '.saropa', 'scan', 'cache')).existsSync(),
        isTrue,
      );
      final warm = await scan(jobs: 1);
      expect(warm.cachedFiles, 12);
      expect(sig(warm), sig(cold));
    });

    test('changed content invalidates just that file', () async {
      await scan(jobs: 1);
      put('lib/h0.dart', _miss);
      final r = await scan(jobs: 1);
      expect(r.cachedFiles, 11);
      expect(r.findings.where((f) => f.file == 'lib/h0.dart'), isEmpty);
    });

    test('catalog change invalidates everything', () async {
      await scan(jobs: 1);
      final reduced = catalog.take(catalog.length ~/ 2).toList();
      final r = await runScanAsync(
        ScanOptions(root: proj.path, jobs: 1),
        reduced,
      );
      expect(r.cachedFiles, 0);
    });

    test(
      'config change (severity / ignore / minConfidence) invalidates',
      () async {
        await scan(jobs: 1);
        expect(
          (await scan(
            jobs: 1,
            config: const ScanConfig(severities: {'string.orEmpty': 'off'}),
          ))
              .cachedFiles,
          0,
        );
        expect(
          (await scan(
            jobs: 1,
            config: const ScanConfig(ignoreRules: {'x'}),
          ))
              .cachedFiles,
          0,
        );
        expect(
          (await scan(
            jobs: 1,
            config: const ScanConfig(minConfidence: 0.9),
          ))
              .cachedFiles,
          0,
        );
        // Only one cache file is kept.
        final files =
            Directory(p.join(proj.path, '.saropa', 'scan', 'cache')).listSync();
        expect(files.length, 1);
      },
    );

    test(
      'lowPriority mode changes do not need cache invalidation but still apply',
      () async {
        put('test/t.dart', _hit);
        final a = await scan(
          jobs: 1,
          config: const ScanConfig(lowPriorityMode: 'normal'),
        );
        final b = await scan(
          jobs: 1,
          config: const ScanConfig(lowPriorityMode: 'low'),
        );
        expect(b.cachedFiles, greaterThan(0));
        final ta = a.findings.firstWhere((f) => f.file == 'test/t.dart');
        final tb = b.findings.firstWhere((f) => f.file == 'test/t.dart');
        expect(tb.severity, 'info');
        expect(tb.confidence, lessThan(ta.confidence));
      },
    );

    test('--no-cache neither reads nor writes', () async {
      final r = await cli(['scan', proj.path, '--no-log', '--no-cache']);
      expect(r.$1, 1);
      expect(
        Directory(p.join(proj.path, '.saropa', 'scan')).existsSync(),
        isFalse,
      );
    });

    test('corrupt cache is ignored', () async {
      await scan(jobs: 1);
      final dir = Directory(p.join(proj.path, '.saropa', 'scan', 'cache'));
      for (final f in dir.listSync().whereType<File>()) {
        f.writeAsStringSync('{not json');
      }
      final r = await scan(jobs: 1);
      expect(r.cachedFiles, 0);
      expect(r.findings, isNotEmpty);
    });
  });

  group('parallel', () {
    test('jobs N gives byte-identical, deterministic output', () async {
      for (var i = 0; i < 150; i++) {
        put('lib/d${i % 7}/f$i.dart', i % 3 == 0 ? _miss : _hit);
      }
      final a = await scan(jobs: 1, cache: false);
      final b = await scan(jobs: 3, cache: false);
      final c = await scan(jobs: 4, cache: false);
      expect(sig(b), sig(a));
      expect(sig(c), sig(a));
      expect(a.findings.length, greaterThanOrEqualTo(100));
      final files = a.findings.map((f) => f.file).toList();
      expect(files, [...files]..sort());
    });

    test('--jobs validated', () async {
      expect((await cli(['scan', proj.path, '--jobs', '0'])).$1, 2);
      expect((await cli(['scan', proj.path, '--jobs', 'x'])).$1, 2);
    });
  });

  group('progress', () {
    test('scan emits valid, monotonic JSONL and a done event', () async {
      for (var i = 0; i < 300; i++) {
        put('lib/f$i.dart', i.isEven ? _hit : _miss);
      }
      final r = await cli([
        'scan',
        proj.path,
        '--progress',
        'jsonl',
        '--jobs',
        '3',
        '--format',
        'json',
      ]);
      expect(
        () => jsonDecode(r.$2),
        returnsNormally,
      ); // stdout stays the report
      final ev = events(r.$3);
      expect(ev.first['event'], 'start');
      expect(ev.first['phases'], ['discover', 'scan']);
      expect(ev.last['event'], 'done');
      expect((ev.last['summary'] as Map)['files'], 300);
      var lastDone = -1;
      var lastElapsed = -1;
      var sawComplete = false;
      for (final e in ev.where(
        (e) => e['event'] == 'progress' && e['phase'] == 'scan',
      )) {
        expect(e['total'], 300);
        expect(e['done'] as int, greaterThanOrEqualTo(lastDone));
        expect(e['elapsedMs'] as int, greaterThanOrEqualTo(lastElapsed));
        expect(e['done'] as int, lessThanOrEqualTo(300));
        expect(e.containsKey('cached'), isTrue);
        lastDone = e['done'] as int;
        lastElapsed = e['elapsedMs'] as int;
        if (lastDone == 300) sawComplete = true;
      }
      expect(sawComplete, isTrue);
      // Warm run reports cached files.
      final w = events(
        (await cli([
          'scan',
          proj.path,
          '--progress',
          'jsonl',
          '--format',
          'json',
        ]))
            .$3,
      );
      expect((w.last['summary'] as Map)['cached'], 300);
    });

    test('throttled to <= 10 events/s', () {
      final sb = StringBuffer();
      final pr = ProgressReporter(ProgressMode.jsonl, sb)..start(['scan']);
      pr.beginPhase('scan', total: 100000);
      for (var i = 1; i < 100000; i++) {
        pr.advance('scan', i, 100000);
      }
      pr.advance('scan', 100000, 100000);
      pr.done({});
      final n =
          events(sb.toString()).where((e) => e['event'] == 'progress').length;
      expect(
        n,
        lessThan(30),
      ); // loop takes well under a second; start + end + a few ticks
    });

    test('errors are reported as an error event', () {
      final sb = StringBuffer();
      ProgressReporter(ProgressMode.jsonl, sb)
        ..start(['scan'])
        ..error('boom');
      expect(events(sb.toString()).last, containsPair('event', 'error'));
    });

    test('dupes and fix emit progress too', () async {
      for (var i = 0; i < 70; i++) {
        put('lib/f$i.dart', _hit);
      }
      final d = events(
        (await cli(['dupes', proj.path, '--progress', 'jsonl', '--jobs', '2']))
            .$3,
      );
      expect(d.first['event'], 'start');
      expect(d.last['event'], 'done');
      expect(d.where((e) => e['phase'] == 'extract'), isNotEmpty);
      final f = events(
        (await cli(['fix', proj.path, '--dry-run', '--progress', 'jsonl'])).$3,
      );
      expect(f.first['phases'], contains('apply'));
      expect(f.last['event'], 'done');
    });

    test(
        'non-TTY without flag prints no progress output (no JSON, no bar/escape codes)',
        () async {
      put('lib/a.dart', _hit);
      final err = (await cli(['scan', proj.path, '--no-log'])).$3;
      expect(err, isNot(contains('"event"')));
      expect(err, isNot(contains('\x1b')));
      expect(err, isNot(contains('\r')));
      expect(
        err.split('\n').where((l) => l.trimLeft().startsWith('{')),
        isEmpty,
      );
    });

    test(
        'text footer is on stderr without the flag, and absent under --progress jsonl',
        () async {
      put('lib/a.dart', _hit);
      final plain = (await cli(['scan', proj.path, '--no-log'])).$3;
      expect(
        plain,
        contains('1 opportunity to use saropa_dart_utils in 1 file'),
      );
      final j = (await cli([
        'scan',
        proj.path,
        '--no-log',
        '--progress',
        'jsonl',
      ]))
          .$3;
      expect(events(j).last['event'], 'done');
    });
  });

  group('cancellation', () {
    test('cancel flushes cache and emits final done event', () async {
      for (var i = 0; i < 400; i++) {
        put('lib/f$i.dart', _hit);
      }
      final token = CancelToken();
      var seen = 0;
      final sb = StringBuffer();
      final pr = _Hooked(sb, () {
        if (++seen == 3) token.cancel('SIGTERM');
      });
      final code = runCli(
        ['scan', proj.path, '--progress', 'jsonl', '--jobs', '1'],
        err: sb,
        out: StringBuffer(),
        cancel: token,
      );
      expect(await code, 143);
      final ev = events(sb.toString());
      expect(ev.last['event'], 'done');
      expect((ev.last['summary'] as Map)['cancelled'], isTrue);
      expect(
        Directory(p.join(proj.path, '.saropa', 'scan', 'cache')).listSync(),
        isNotEmpty,
      );
      pr.dispose();
    });

    test(
      'cancelled-before-start scan does no work and still returns',
      () async {
        put('lib/a.dart', _hit);
        final t = CancelToken()..cancel('SIGINT');
        final r = await scan(cancel: t, jobs: 1);
        expect(r.cancelled, isTrue);
        expect(r.findings, isEmpty);
      },
    );

    test(
      'real SIGTERM stops promptly, flushes cache, emits final event',
      () async {
        for (var i = 0; i < 3000; i++) {
          put('lib/d${i % 30}/f$i.dart', _hit);
        }
        final proc = await Process.start(
            Platform.resolvedExecutable,
            [
              'run',
              'bin/saropa_scan.dart',
              'scan',
              proj.path,
              '--progress',
              'jsonl',
              '--jobs',
              '2',
              '--format',
              'json',
              '--output',
              p.join(proj.path, 'out.json'),
            ],
            workingDirectory: Directory.current.path);
        final lines = <String>[];
        final firstProgress = Completer<void>();
        proc.stderr
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen((l) {
          lines.add(l);
          if (l.contains('"phase":"scan"') &&
              !firstProgress.isCompleted &&
              l.contains('"done":') &&
              !l.contains('"done":0,')) {
            firstProgress.complete();
          }
        });
        proc.stdout.drain<void>();
        await firstProgress.future.timeout(const Duration(seconds: 90));
        final sw = Stopwatch()..start();
        proc.kill(ProcessSignal.sigterm);
        final code = await proc.exitCode.timeout(const Duration(seconds: 15));
        expect(sw.elapsed, lessThan(const Duration(seconds: 10)));
        expect(code, 143);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final last = jsonDecode(lines.last) as Map<String, dynamic>;
        expect(last['event'], 'done');
        expect((last['summary'] as Map)['cancelled'], isTrue);
        expect(
          Directory(p.join(proj.path, '.saropa', 'scan', 'cache')).listSync(),
          isNotEmpty,
        );
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );
  });

  test('lowPriority skip/low/normal still behave (via async engine)', () async {
    put('lib/a.dart', _hit);
    put('test/a.dart', _hit);
    expect(
      (await scan(config: const ScanConfig(lowPriorityMode: 'skip')))
          .filesScanned,
      1,
    );
    expect(
      (await scan(config: const ScanConfig(lowPriorityMode: 'normal')))
          .filesScanned,
      2,
    );
    final low = await scan(config: const ScanConfig(lowPriorityMode: 'low'));
    expect(
      low.findings
          .where((f) => f.file.startsWith('test/'))
          .every((f) => f.severity == 'info'),
      isTrue,
    );
  });

  test('benchmark: generated 5k-file tree, cold vs warm cache', () async {
    const n = 5000;
    final fixtures = [
      for (final f in ['a', 'b', 'clean'])
        File('test/fixtures/sample/lib/$f.dart').readAsStringSync(),
    ];
    for (var i = 0; i < n; i++) {
      final kind =
          i % 4; // 25% fixture a/b hits, 25% clean, 50% filler (prefilter food)
      final body = kind == 0
          ? fixtures[0]
          : kind == 1
              ? fixtures[1]
              : kind == 2
                  ? fixtures[2]
                  : 'int add$i(int a, int b) => a + b + $i;\nclass C$i { final int x = $i; int get y => x * 2; }\n';
      put('lib/pkg${i % 50}/file$i.dart', '$body\nint marker$i() => $i;\n');
    }
    final times = <String, int>{};
    Future<ScanResult> timed(
      String label,
      Future<ScanResult> Function() f,
    ) async {
      final sw = Stopwatch()..start();
      final r = await f();
      times[label] = sw.elapsedMilliseconds;
      return r;
    }

    final seq = await timed(
      'cold jobs=1 no-cache',
      () => scan(jobs: 1, cache: false),
    );
    final cold = await timed(
      'cold jobs=${defaultJobs()}',
      () => scan(cache: true),
    );
    final warm = await timed('warm cache', () => scan(cache: true));
    // ignore: avoid_print
    print(
      'BENCH files=$n findings=${cold.findings.length} prefiltered=${cold.prefilteredFiles} '
      'jobs=${defaultJobs()} cores=${Platform.numberOfProcessors} ${times.entries.map((e) => '${e.key}=${e.value}ms').join(' ')}',
    );
    expect(cold.filesScanned, n);
    expect(warm.cachedFiles, n);
    expect(sig(warm), sig(cold));
    expect(sig(cold), sig(seq));
    expect(times['warm cache']!, lessThan(times['cold jobs=1 no-cache']!));
  }, timeout: const Timeout(Duration(minutes: 5)));
}

/// Helper kept for symmetry: counts progress writes through a hook (see cancellation test).
class _Hooked {
  _Hooked(StringBuffer sb, void Function() onLine)
      : _t = Timer.periodic(const Duration(milliseconds: 1), (_) {
          final n = '\n'.allMatches(sb.toString()).length;
          while (_seen < n) {
            _seen++;
            onLine();
          }
        });
  static int _seen = 0;
  final Timer _t;
  void dispose() {
    _t.cancel();
    _seen = 0;
  }
}
