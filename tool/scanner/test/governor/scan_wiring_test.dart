import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/catalog/catalog.dart';
import 'package:saropa_scan/src/config.dart';
import 'package:saropa_scan/src/governor/governor.dart';
import 'package:saropa_scan/src/scan.dart';
import 'package:test/test.dart';

/// Governor wiring in runScanAsync (worker gate, onBatch hooks, --max-cpu, --max-memory, polite mode)
/// driven by injected samplers: no real machine state involved.
void main() {
  late Directory proj;
  late List<CatalogEntry> catalog;
  setUpAll(() async => catalog = loadCatalog(await defaultCatalogDir()));
  setUp(() => proj = Directory.systemTemp.createTempSync('govscan_'));
  tearDown(() => proj.deleteSync(recursive: true));

  void makeFiles(int n) {
    Directory(p.join(proj.path, 'lib')).createSync();
    File(p.join(proj.path, 'pubspec.yaml')).writeAsStringSync('name: g\n');
    for (var i = 0; i < n; i++) {
      File('test/fixtures/sample/lib/a.dart')
          .copySync(p.join(proj.path, 'lib', 'f$i.dart'));
    }
  }

  Governor gov({
    List<SystemSample>? samples,
    List<ProcSample>? procs,
    int rss = 50,
    GovernorOptions? o,
  }) =>
      Governor(
        sampler: FakeSampler(
          samples ??
              <SystemSample>[
                const SystemSample(
                  cores: 4,
                  load1: 0.1,
                  freeMemMb: 8000,
                  totalMemMb: 16000,
                  source: 'fake',
                ),
              ],
        ),
        lister: FakeLister(procs ?? const <ProcSample>[]),
        priority: PriorityController(),
        rssMb: () => rss,
        options: o ??
            const GovernorOptions(
              lock: LockPolicy.off,
              maxConcurrentScans: 0,
              changePriority: false,
              maxJobs: 3,
            ),
      );

  ScanOptions opts(GovernorSession? s, {int? jobs}) => ScanOptions(
        root: proj.path,
        config: const ScanConfig(),
        useCache: false,
        useGitignore: false,
        governor: s,
        jobs: jobs,
      );

  test(
    'pool gated by WorkerGate gives the same findings as the ungoverned scan',
    () async {
      makeFiles(80);
      final plain = await runScanAsync(opts(null, jobs: 3), catalog);
      final s = await gov().session(proj.path);
      final governed = await runScanAsync(opts(s), catalog);
      expect(governed.incomplete, isFalse);
      expect(governed.findings.length, plain.findings.length);
      expect(governed.filesScanned, 80);
      s.release();
    },
  );

  test(
    '--max-memory: pool stops early and reports incomplete results',
    () async {
      makeFiles(200);
      final g = gov(
        rss: 10000,
        o: const GovernorOptions(
          lock: LockPolicy.off,
          maxConcurrentScans: 0,
          changePriority: false,
          maxJobs: 2,
          maxMemoryMb: 100,
        ),
      );
      final s = await g.session(proj.path);
      final r = await runScanAsync(opts(s), catalog);
      expect(r.incomplete, isTrue);
      expect(r.errors.join('\n'), contains('results may be incomplete'));
      expect(r.filesScanned, lessThan(200));
      expect(s.incomplete, isTrue);
      expect(s.footerLines().join('\n'), contains('results may be incomplete'));
      s.release();
    },
  );

  test('--max-memory: sequential path stops after the first batch', () async {
    makeFiles(5);
    final g = gov(
      rss: 10000,
      o: const GovernorOptions(
        lock: LockPolicy.off,
        maxConcurrentScans: 0,
        changePriority: false,
        maxJobs: 2,
        maxMemoryMb: 100,
      ),
    );
    final s = await g.session(proj.path);
    final r = await runScanAsync(opts(s), catalog);
    expect(r.incomplete, isTrue);
    s.release();
  });

  test(
    '--max-cpu duty cycling reports the cap and still scans everything',
    () async {
      makeFiles(6);
      final g = gov(
        o: const GovernorOptions(
          lock: LockPolicy.off,
          maxConcurrentScans: 0,
          changePriority: false,
          maxJobs: 3,
          maxCpuPercent: 10,
        ),
      );
      final s = await g.session(proj.path);
      final r = await runScanAsync(opts(s), catalog);
      expect(r.incomplete, isFalse);
      expect(r.filesScanned, 6);
      expect(s.summary()['throttled'], isTrue);
      expect(s.footerLines().join('\n'), contains('capped at 10% CPU'));
      s.release();
    },
  );

  test(
    'polite mode: a busy analyzer throttles the scan and says why',
    () async {
      makeFiles(6);
      final g = gov(
        procs: <ProcSample>[
          const ProcSample(9, 'dart run saropa_lints:lsp_server', 90),
        ],
      );
      final s = await g.session(proj.path);
      final r = await runScanAsync(opts(s), catalog);
      expect(r.filesScanned, 6);
      expect(s.footerLines().join('\n'), contains('saropa_lints'));
      s.release();
    },
  );

  test('size cap and nesting guard report "skipped" errors', () async {
    makeFiles(2);
    File(p.join(proj.path, 'lib', 'big.dart'))
        .writeAsStringSync('// ${'x' * 3000}\n');
    File(p.join(proj.path, 'lib', 'deep.dart'))
        .writeAsStringSync('var x = ${'(' * 2000}1${')' * 2000};\n');
    final r = await runScanAsync(
      ScanOptions(
        root: proj.path,
        config: const ScanConfig(),
        useCache: false,
        useGitignore: false,
        maxFileBytes: 2048,
      ),
      catalog,
    );
    expect(
      r.errors.where(
        (e) => e.contains('big.dart') && e.contains('skipped: too large'),
      ),
      hasLength(1),
    );
    final r2 = await runScanAsync(
      ScanOptions(
        root: proj.path,
        config: const ScanConfig(),
        useCache: false,
        useGitignore: false,
      ),
      catalog,
    );
    expect(
      r2.errors.where(
        (e) => e.contains('deep.dart') && e.contains('too deeply nested'),
      ),
      hasLength(1),
    );
  });
}
