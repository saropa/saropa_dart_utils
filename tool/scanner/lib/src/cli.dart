/// Command line front end (`bin/saropa_scan.dart` is a thin wrapper).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import 'catalog/catalog.dart';
import 'config.dart';
import 'config_edit.dart';
import 'discovery.dart' show readExcludeFile;
import 'models.dart';
import 'progress.dart';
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
  exclude   list | add <glob> | remove <glob>: edit `exclude:` in saropa_scan.yaml

Exit codes: 0 clean, 1 findings at/above --fail-on, 2 tool error,
130/143 interrupted (SIGINT/SIGTERM; cache flushed, final progress event emitted).
Run `saropa_scan <command> --help` for options.''';

/// Flags shared by `scan`, `dupes` and `fix` (contract v2).
void addCommonFlags(ArgParser parser) {
  parser
    ..addOption('progress',
        allowed: <String>['auto', 'jsonl', 'bar', 'none'],
        defaultsTo: 'auto',
        help: 'jsonl = events on stderr; auto = single-line bar on a TTY, silent otherwise')
    ..addOption('jobs', abbr: 'j', help: 'Parallel worker isolates (default: cores - 1)')
    ..addFlag('no-cache', negatable: false, help: 'Ignore and do not write .saropa_scan/cache/')
    ..addFlag('no-gitignore', negatable: false, help: 'Do not honour .gitignore files')
    ..addMultiOption('exclude', help: 'Extra exclude glob (repeatable)')
    ..addOption('exclude-from', help: 'File with one exclude glob per line');
}

/// Parsed [addCommonFlags] values.
class CommonOptions {
  CommonOptions({required this.jobs, required this.useCache, required this.useGitignore, required this.excludes});

  factory CommonOptions.from(ArgResults res) {
    final j = res['jobs'] as String?;
    int? jobs;
    if (j != null) {
      jobs = int.tryParse(j);
      if (jobs == null || jobs < 1) throw FormatException('--jobs must be a positive integer, got "$j"');
    }
    final from = res['exclude-from'] as String?;
    return CommonOptions(
      jobs: jobs,
      useCache: res['no-cache'] != true,
      useGitignore: res['no-gitignore'] != true,
      excludes: <String>[...(res['exclude'] as List<String>), if (from != null) ...readExcludeFile(from)],
    );
  }

  final int? jobs;
  final bool useCache;
  final bool useGitignore;
  final List<String> excludes;
}

int _interruptCode(CancelToken c) => c.reason == 'SIGINT' ? 130 : (c.reason == 'SIGTERM' ? 143 : 2);

/// Runs the CLI and returns the exit code.
///
/// [cancel] lets embedders (and tests) cancel a run; when null, SIGINT/SIGTERM
/// are wired to an internal token.
Future<int> runCli(List<String> args, {StringSink? out, StringSink? err, CancelToken? cancel}) async {
  final o = out ?? stdout;
  final e = err ?? stderr;
  if (args.isEmpty || args.first == '--help' || args.first == '-h' || args.first == 'help') {
    o.writeln(_usage);
    return args.isEmpty ? 2 : 0;
  }
  final cmd = args.first;
  final rest = args.sublist(1);
  final token = cancel ?? CancelToken();
  final subs = <StreamSubscription<ProcessSignal>>[];
  if (cancel == null && (cmd == 'scan' || cmd == 'fix' || cmd == 'dupes')) {
    for (final sig in <ProcessSignal>[ProcessSignal.sigint, ProcessSignal.sigterm]) {
      try {
        subs.add(sig.watch().listen((_) => token.cancel(sig == ProcessSignal.sigint ? 'SIGINT' : 'SIGTERM')));
      } on Object {
        // Signal not supported on this platform.
      }
    }
  }
  try {
    switch (cmd) {
      case 'scan':
        return await _scan(rest, o, e, token);
      case 'catalog':
        return await _catalog(rest, o, e);
      case 'init':
        return _init(rest, o, e);
      case 'exclude':
        return _exclude(rest, o, e);
      default:
        final runner = optionalRunners()[cmd];
        if (runner == null) {
          e.writeln('Unknown command: $cmd\n\n$_usage');
          return 2;
        }
        return await _dispatch(runner, rest, o, e, token);
    }
  } on FormatException catch (ex) {
    e.writeln('Error: ${ex.message}');
    return 2;
  } on Object catch (ex) {
    e.writeln('Error: $ex');
    return 2;
  } finally {
    for (final s in subs) {
      unawaited(s.cancel());
    }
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

Future<int> _dispatch(SubcommandRunner r, List<String> rest, StringSink o, StringSink e, CancelToken cancel) async {
  final parser = ArgParser();
  r.configure(parser);
  if (!parser.options.containsKey('progress')) addCommonFlags(parser);
  final res = parser.parse(rest);
  if (res['help'] == true) {
    o.writeln('saropa_scan ${r.name} - ${r.description}\n${parser.usage}');
    return 0;
  }
  final start = res.rest.isNotEmpty ? res.rest.first : Directory.current.path;
  final root = findProjectRoot(start);
  final common = CommonOptions.from(res);
  final cfg0 = ScanConfig.load(root);
  final cfg = cfg0.copyWith(exclude: <String>[...cfg0.exclude, ...common.excludes]);
  final catalog = await _loadAll(cfg, root, null);
  return r.run(
    res,
    RunContext(
      root: root,
      config: cfg,
      catalog: catalog,
      out: o,
      err: e,
      progress: progressFor(res['progress'] as String?, e),
      cancel: cancel,
      jobs: common.jobs,
      useCache: common.useCache,
      useGitignore: common.useGitignore,
    ),
  );
}

Future<int> _scan(List<String> rest, StringSink o, StringSink e, CancelToken cancel) async {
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
  addCommonFlags(parser);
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
  final common = CommonOptions.from(res);
  final cfg0 = ScanConfig.load(root, path: res['config'] as String?);
  final cfg = cfg0.copyWith(
    lowPriorityMode: res['low-priority'] as String?,
    exclude: <String>[...cfg0.exclude, ...common.excludes],
  );
  final catalog = await _loadAll(cfg, root, res['catalog-dir'] as String?);
  if (catalog.isEmpty) {
    e.writeln('Catalog is empty or not found (set SAROPA_SCAN_CATALOG or --catalog-dir).');
    return 2;
  }
  final absTarget = p.normalize(p.absolute(target));
  final scanPaths = absTarget == p.normalize(root) ? <String>[] : <String>[absTarget];

  final minConfStr = res['min-confidence'] as String?;
  final minConf = minConfStr == null ? null : double.parse(minConfStr);
  final progress = progressFor(res['progress'] as String?, e);
  progress.start(<String>['discover', 'scan']);
  final ScanResult result;
  try {
    result = await runScanAsync(
      ScanOptions(
        root: root,
        paths: scanPaths,
        config: cfg,
        minConfidence: minConf,
        changedSince: res['changed-since'] as String?,
        baselinePath: res['baseline'] as String?,
        jobs: common.jobs,
        useCache: common.useCache && res['no-log'] != true, // --no-log = leave no .saropa_scan/ files
        useGitignore: common.useGitignore,
        progress: progress,
        cancel: cancel,
      ),
      catalog,
    );
  } on Object catch (ex) {
    progress.error('$ex');
    rethrow;
  }
  if (result.cancelled) {
    progress.done(<String, dynamic>{
      'cancelled': true,
      'signal': result.cancelReason,
      'files': result.filesScanned,
      'cached': result.cachedFiles,
    });
    return _interruptCode(cancel);
  }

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
  progress.done(<String, dynamic>{
    'files': result.filesScanned,
    'findings': result.findings.length,
    'cached': result.cachedFiles,
    'prefiltered': result.prefilteredFiles,
    'errors': result.errors.length,
    'exitCode': code,
  });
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

int _exclude(List<String> rest, StringSink o, StringSink e) {
  final parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addOption('root', help: 'Project root (default: nearest saropa_scan.yaml / pubspec.yaml from cwd)')
    ..addOption('config', help: 'Path to saropa_scan.yaml')
    ..addFlag('json', negatable: false, help: 'list: print a JSON array')
    ..addFlag('all', negatable: false, help: 'list: include built-in default excludes');
  final res = parser.parse(rest);
  if (res['help'] == true || res.rest.isEmpty) {
    o.writeln('Usage: saropa_scan exclude list|add <glob>|remove <glob> [options]\n${parser.usage}');
    return res['help'] == true ? 0 : 2;
  }
  final root = res['root'] != null ? p.normalize(p.absolute(res['root'] as String)) : findProjectRoot(Directory.current.path);
  final file = configFileFor(root, path: res['config'] as String?);
  final sub = res.rest.first;
  final glob = res.rest.length > 1 ? res.rest[1] : null;
  switch (sub) {
    case 'list':
      final user = readExcludes(file);
      final all = <String>[if (res['all'] == true) ...defaultExcludes, ...user];
      if (res['json'] == true) {
        o.writeln(jsonEncode(all));
      } else if (all.isEmpty) {
        o.writeln('(no excludes in ${file.path})');
      } else {
        all.forEach(o.writeln);
      }
      return 0;
    case 'add':
      if (glob == null) {
        e.writeln('exclude add needs a glob.');
        return 2;
      }
      final added = addExclude(file, glob);
      o.writeln(added ? 'Added "$glob" to ${file.path}' : '"$glob" is already excluded.');
      return 0;
    case 'remove':
      if (glob == null) {
        e.writeln('exclude remove needs a glob.');
        return 2;
      }
      final removed = removeExclude(file, glob);
      o.writeln(removed ? 'Removed "$glob" from ${file.path}' : '"$glob" was not in ${file.path}.');
      return removed ? 0 : 1;
    default:
      e.writeln('Unknown exclude action: $sub (use list, add, remove).');
      return 2;
  }
}
