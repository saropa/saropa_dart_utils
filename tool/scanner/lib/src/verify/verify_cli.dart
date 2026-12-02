/// Standalone entry point: `dart run lib/src/verify/verify_cli.dart [options]`.
/// Also callable as [runVerifyCatalog] from the main CLI (see WIRING.md).
library;

import 'dart:io';

import 'package:args/args.dart';

import '../catalog/catalog.dart';
import 'verify_catalog.dart';

/// Runs verification from command-line style [args]; returns the exit code
/// (0 = no safe rule diverges, 1 = a safe rule diverges, 2 = usage error).
Future<int> runVerifyCatalog(List<String> args, {IOSink? out}) async {
  final IOSink o = out ?? stdout;
  final ArgParser parser = ArgParser()
    ..addOption(
      'catalog-dir',
      help: 'catalog directory (default: package assets/catalog)',
    )
    ..addOption(
      'repo-root',
      help:
          'saropa_dart_utils package root (default: found above the catalog dir)',
    )
    ..addOption(
      'out-dir',
      help: 'where verification.json/VERIFICATION.md go (default: catalog dir)',
    )
    ..addOption('batch-size', defaultsTo: '40')
    ..addOption('dart', help: 'dart executable to run harnesses with')
    ..addOption(
      'tz',
      defaultsTo: 'America/New_York',
      help: 'TZ for local-DateTime samples (DST edge cases)',
    )
    ..addFlag(
      'fetch-packages',
      defaultsTo: false,
      help:
          'OPT-IN: `dart pub get` third-party packages missing from the pub cache (network; fetched package code then runs in the harness)',
    )
    ..addFlag(
      'allow-exec',
      defaultsTo: false,
      negatable: false,
      help:
          'REQUIRED: run generated harness code (executes code; no OS sandbox)',
    )
    ..addFlag(
      'trust-repo-package-config',
      defaultsTo: false,
      negatable: false,
      help:
          'resolve third-party packages from the repo .dart_tool/package_config.json',
    )
    ..addFlag('help', abbr: 'h', negatable: false);
  final ArgResults r;
  try {
    r = parser.parse(args);
  } on FormatException catch (e) {
    o.writeln('${e.message}\n${parser.usage}');
    return 2;
  }
  if (r.flag('help')) {
    o.writeln(parser.usage);
    return 0;
  }
  if (r.flag('allow-exec'))
    stderr.writeln(
      'warning: --allow-exec runs generated harness code with no OS sandbox.',
    );
  if (r.flag('fetch-packages'))
    stderr.writeln(
      'warning: --fetch-packages runs `dart pub get` (network) and later executes the fetched package code.',
    );
  final Directory dir = r.option('catalog-dir') != null
      ? Directory(r.option('catalog-dir')!)
      : await defaultCatalogDir();
  final VerificationReport report = await verifyCatalog(
    catalogDir: dir,
    repoRoot: r.option('repo-root'),
    outDir:
        r.option('out-dir') != null ? Directory(r.option('out-dir')!) : null,
    batchSize: int.tryParse(r.option('batch-size') ?? '') ?? 40,
    dartExe: r.option('dart'),
    timeZone: r.option('tz'),
    fetchPackages: r.flag('fetch-packages'),
    log: (String m) => o.writeln(m),
    allowExec: r.flag('allow-exec'),
    trustRepoPackageConfig: r.flag('trust-repo-package-config'),
  );
  final Map<String, dynamic> j = report.toJson();
  o.writeln('verification: ${j['summary']}');
  final List<CatalogEntry> entries = loadCatalog(dir);
  final Set<String> safeIds = <String>{
    for (final CatalogEntry e in entries)
      if (e.safety == 'safe') e.id,
  };
  final bool badSafe = report.byRule.entries.any(
    (MapEntry<String, List<VerifyOutcome>> e) =>
        safeIds.contains(e.key) && aggregateStatus(e.value) == 'diverged',
  );
  return badSafe ? 1 : 0;
}

Future<void> main(List<String> args) async {
  exitCode = await runVerifyCatalog(args);
}
