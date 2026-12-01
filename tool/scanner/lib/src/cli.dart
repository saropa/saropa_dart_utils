/// Command line front end (`bin/saropa_scan.dart` is a thin wrapper).
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import 'catalog/catalog.dart';
import 'config.dart';
import 'models.dart';
import 'report/report.dart';
import 'runner_api.dart';
import 'runner_wiring.dart';
import 'scan.dart';

const String _usage = '''saropa_scan - find code that duplicates saropa_dart_utils

Usage: saropa_scan <command> [options]

Commands:
  scan      Scan a path for code replaceable by saropa_dart_utils
  fix       Apply fixes (WS-C)
  dupes     Find repeated code that should become a util (WS-B)
  catalog   Inspect or refresh the util catalog
  init      Write a starter saropa_scan.yaml

Exit codes: 0 clean, 1 findings at/above --fail-on, 2 tool error.
Run `saropa_scan <command> --help` for options.''';

/// Runs the CLI and returns the exit code.
Future<int> runCli(List<String> args, {StringSink? out, StringSink? err}) async {
  final o = out ?? stdout;
  final e = err ?? stderr;
  if (args.isEmpty || args.first == '--help' || args.first == '-h' || args.first == 'help') {
    o.writeln(_usage);
    return args.isEmpty ? 2 : 0;
  }
  final cmd = args.first;
  final rest = args.sublist(1);
  try {
    switch (cmd) {
      case 'scan':
        return await _scan(rest, o, e);
      case 'catalog':
        return await _catalog(rest, o, e);
      case 'init':
        return _init(rest, o, e);
      default:
        final runner = optionalRunners()[cmd];
        if (runner == null) {
          e.writeln('Unknown command: $cmd\n\n$_usage');
          return 2;
        }
        return await _dispatch(runner, rest, o, e);
    }
  } on FormatException catch (ex) {
    e.writeln('Error: ${ex.message}');
    return 2;
  } on Object catch (ex) {
    e.writeln('Error: $ex');
    return 2;
  }
}

/// Nearest ancestor of [start] holding saropa_scan.yaml or pubspec.yaml.
String findProjectRoot(String start) {
  var dir = p.normalize(p.absolute(start));
  if (FileSystemEntity.isFileSync(dir)) dir = p.dirname(dir);
  final origin = dir;
  while (true) {
    if (File(p.join(dir, configFileName)).existsSync() || File(p.join(dir, 'pubspec.yaml')).existsSync()) {
      return dir;
    }
    final parent = p.dirname(dir);
    if (parent == dir) return origin;
    dir = parent;
  }
}

Future<List<CatalogEntry>> _loadAll(ScanConfig cfg, String root, String? override) async {
  final dirs = <Directory>[
    if (override != null) Directory(override) else await defaultCatalogDir(),
    for (final d in cfg.catalogDirs) Directory(p.isAbsolute(d) ? d : p.join(root, d)),
  ];
  final all = <CatalogEntry>[];
  for (final d in dirs) {
    all.addAll(loadCatalog(d));
  }
  return all;
}

Future<int> _dispatch(SubcommandRunner r, List<String> rest, StringSink o, StringSink e) async {
  final parser = ArgParser();
  r.configure(parser);
  final res = parser.parse(rest);
  if (res['help'] == true) {
    o.writeln('saropa_scan ${r.name} - ${r.description}\n${parser.usage}');
    return 0;
  }
  final start = res.rest.isNotEmpty ? res.rest.first : Directory.current.path;
  final root = findProjectRoot(start);
  final cfg = ScanConfig.load(root);
  final catalog = await _loadAll(cfg, root, null);
  return r.run(res, RunContext(root: root, config: cfg, catalog: catalog, out: o, err: e));
}

Future<int> _scan(List<String> rest, StringSink o, StringSink e) async {
  final parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addOption('format', abbr: 'f', defaultsTo: 'text', allowed: <String>['text', 'json', 'jsonl', 'sarif', 'md', 'html'])
    ..addOption('output', abbr: 'o', help: 'Write the report to a file instead of stdout')
    ..addOption('min-confidence', help: 'Hide findings below this confidence (0-1)')
    ..addOption('changed-since', help: 'Only scan files changed since this git ref')
    ..addOption('baseline', help: 'Ignore findings recorded in this baseline file')
    ..addOption('write-baseline', help: 'Write current findings to this baseline file')
    ..addOption('fail-on', allowed: <String>['info', 'warning', 'none'], help: 'Severity that makes exit code 1')
    ..addOption('config', help: 'Path to saropa_scan.yaml')
    ..addOption('low-priority',
        allowed: <String>['skip', 'low', 'normal'],
        help: 'How to treat tests/examples/tooling (default from config: low)')
    ..addOption('catalog-dir', help: 'Override the catalog directory')
    ..addFlag('no-log', negatable: false, help: 'Do not write .saropa_scan/ project log');
  final res = parser.parse(rest);
  if (res['help'] == true) {
    o.writeln('Usage: saropa_scan scan [path] [options]\n${parser.usage}');
    return 0;
  }
  final target = res.rest.isNotEmpty ? res.rest.first : Directory.current.path;
  if (!FileSystemEntity.isDirectorySync(target) && !FileSystemEntity.isFileSync(target)) {
    e.writeln('Path not found: $target');
    return 2;
  }
  final root = findProjectRoot(target);
  final cfg = ScanConfig.load(root, path: res['config'] as String?)
      .copyWith(lowPriorityMode: res['low-priority'] as String?);
  final catalog = await _loadAll(cfg, root, res['catalog-dir'] as String?);
  if (catalog.isEmpty) {
    e.writeln('Catalog is empty or not found (set SAROPA_SCAN_CATALOG or --catalog-dir).');
    return 2;
  }
  final absTarget = p.normalize(p.absolute(target));
  final scanPaths = absTarget == p.normalize(root) ? <String>[] : <String>[absTarget];

  final minConfStr = res['min-confidence'] as String?;
  final minConf = minConfStr == null ? null : double.parse(minConfStr);
  final result = runScan(
    ScanOptions(
      root: root,
      paths: scanPaths,
      config: cfg,
      minConfidence: minConf,
      changedSince: res['changed-since'] as String?,
      baselinePath: res['baseline'] as String?,
    ),
    catalog,
  );

  for (final err in result.errors) {
    e.writeln('warning: $err');
  }
  final format = res['format'] as String;
  final text = render(format, result.findings, root: root, filesScanned: result.filesScanned);
  final outFile = res['output'] as String?;
  if (outFile != null) {
    File(outFile)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
  } else {
    o.write(text);
  }
  final wb = res['write-baseline'] as String?;
  if (wb != null) writeBaseline(wb, result.findings);

  final failOn = (res['fail-on'] as String?) ?? cfg.failOn;
  final code = _exitCode(result, failOn);
  if (res['no-log'] != true) {
    ProjectLog(root).record(
      command: 'scan',
      findings: result.findings,
      filesScanned: result.filesScanned,
      exitCode: code,
      elapsed: result.elapsed,
      errors: result.errors,
    );
  }
  return code;
}

int _exitCode(ScanResult r, String failOn) {
  if (r.errors.any((m) => m.startsWith('Path not found'))) return 2;
  if (failOn == 'none') return 0;
  final hit = r.findings.any((Finding f) => failOn == 'info' || f.severity == 'warning');
  return hit ? 1 : 0;
}

Future<int> _catalog(List<String> rest, StringSink o, StringSink e) async {
  final parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addFlag('refresh', negatable: false, help: 'Regenerate generated.json from the library sources')
    ..addOption('lib', help: 'Library lib/ directory to derive entries from')
    ..addOption('catalog-dir', help: 'Catalog directory (default: assets/catalog)')
    ..addFlag('list', negatable: false, help: 'List matchable rules');
  final res = parser.parse(rest);
  if (res['help'] == true) {
    o.writeln('Usage: saropa_scan catalog [--refresh] [--list]\n${parser.usage}');
    return 0;
  }
  final dir = res['catalog-dir'] != null ? Directory(res['catalog-dir'] as String) : await defaultCatalogDir();
  if (res['refresh'] == true) {
    var libPath = res['lib'] as String?;
    if (libPath == null) {
      var d = p.normalize(p.absolute(dir.path));
      for (var i = 0; i < 6 && libPath == null; i++) {
        d = p.dirname(d);
        final pub = File(p.join(d, 'pubspec.yaml'));
        if (pub.existsSync() && pub.readAsStringSync().contains(RegExp(r'^name:\s*saropa_dart_utils', multiLine: true))) {
          libPath = p.join(d, 'lib');
        }
      }
    }
    if (libPath == null || !Directory(libPath).existsSync()) {
      e.writeln('Cannot find the library lib/ directory; pass --lib.');
      return 2;
    }
    final entries = generateCatalog(Directory(libPath));
    writeGenerated(dir, entries);
    o.writeln('Wrote ${entries.length} entries to ${p.join(dir.path, 'generated.json')}');
    return 0;
  }
  final all = loadCatalog(dir);
  final matchable = all.where((x) => x.isMatchable).toList();
  o.writeln('${all.length} entries (${matchable.length} matchable rules) in ${dir.path}');
  if (res['list'] == true) {
    for (final x in matchable) {
      o.writeln('  ${x.id}  [${x.matcher}, ${x.safety}, ${x.confidence}]');
    }
  }
  return 0;
}

int _init(List<String> rest, StringSink o, StringSink e) {
  final parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addFlag('force', negatable: false);
  final res = parser.parse(rest);
  if (res['help'] == true) {
    o.writeln('Usage: saropa_scan init [dir] [--force]\n${parser.usage}');
    return 0;
  }
  final dir = res.rest.isNotEmpty ? res.rest.first : Directory.current.path;
  final f = File(p.join(dir, configFileName));
  if (f.existsSync() && res['force'] != true) {
    e.writeln('${f.path} already exists (use --force to overwrite).');
    return 2;
  }
  f.writeAsStringSync(initTemplate);
  o.writeln('Wrote ${f.path}');
  o.writeln('Tip: add ".saropa_scan/" to your .gitignore.');
  return 0;
}
