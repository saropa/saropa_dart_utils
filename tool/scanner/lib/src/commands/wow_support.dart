/// Shared plumbing for the `wow_*.dart` subcommands: root resolution, scanning
/// to plain-map findings, file discovery and small JSON helpers.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../catalog/catalog.dart';
import '../clones/clone_runner.dart';
import '../config.dart';
import '../discovery.dart';
import '../fix/journal.dart'
    show UnsafePathException, atomicWrite, safeProjectPath, userOutputPath;
import '../models.dart' as m;
import '../progress.dart' show CancelToken;
import '../report/report.dart' show toJsonDocument;
import '../runner_api.dart';
import '../scan.dart';
import '../state_dir.dart';

/// Pretty JSON encoder used for every `--json` output.
const JsonEncoder prettyJson = JsonEncoder.withIndent('  ');

/// Adds `--root` to [parser].
void addRootOption(ArgParser parser) {
  parser.addOption(
    'root',
    help: 'Project root (default: nearest saropa_scan.yaml / pubspec.yaml)',
  );
}

/// Project root for this invocation: `--root` when given, else the context's.
String rootOf(ArgResults args, RunContext c) {
  final String? r =
      args.options.contains('root') ? args['root'] as String? : null;
  if (r == null) return c.root;
  return _findRoot(r);
}

String _findRoot(String start) {
  String dir = p.normalize(p.absolute(start));
  if (FileSystemEntity.isFileSync(dir)) dir = p.dirname(dir);
  final String origin = dir;
  while (true) {
    // Either marker file identifies the project root.
    if (File(p.join(dir, configFileName)).existsSync() ||
        File(p.join(dir, 'pubspec.yaml')).existsSync()) {
      return dir;
    }
    final String parent = p.dirname(dir);
    if (parent == dir) return origin;
    dir = parent;
  }
}

/// Scan config for [root] (reuses the context's when it is the same project).
ScanConfig configFor(String root, RunContext c) =>
    p.equals(root, c.root) ? c.config : ScanConfig.load(root);

/// Optional positional scan path (`args.rest[offset]`) resolved against cwd;
/// null when absent. A path that does not exist yields a [FormatException].
String? targetPath(ArgResults args, {int offset = 0}) {
  if (args.rest.length <= offset) return null;
  final String t = p.normalize(p.absolute(args.rest[offset]));
  if (!FileSystemEntity.isDirectorySync(t) && !FileSystemEntity.isFileSync(t)) {
    throw FormatException('Path not found: ${args.rest[offset]}');
  }
  return t;
}

/// Reads `--files-from` (one path per line, `-` = stdin) into absolute paths.
List<String> readFilesFrom(String spec, String root) {
  final String text =
      spec == '-' ? _readStdin() : File(spec).readAsStringSync();
  return <String>[
    for (final String l in const LineSplitter().convert(text))
      if (l.trim().isNotEmpty)
        p.normalize(p.isAbsolute(l.trim()) ? l.trim() : p.join(root, l.trim())),
  ];
}

String _readStdin() {
  final StringBuffer b = StringBuffer();
  String? l;
  while ((l = stdin.readLineSync()) != null) {
    b.writeln(l);
  }
  return b.toString();
}

/// Outcome of [scanProject].
class WowScan {
  WowScan(this.findings, this.filesScanned, this.errors, {this.cancelCode});

  /// Contract findings as plain maps.
  final List<Map<String, dynamic>> findings;
  final int filesScanned;
  final List<String> errors;

  /// Non-null when the run was cancelled (SIGINT 130 / SIGTERM 143).
  final int? cancelCode;
}

/// Runs the normal scanner and returns contract findings as maps. [cancel]
/// replaces the context's token for callers that own their stop condition.
Future<WowScan> scanProject(
  RunContext c, {
  required String root,
  List<String> paths = const <String>[],
  bool useCache = true,
  CancelToken? cancel,
}) async {
  c.progress.start(<String>['discover', 'scan']);
  final ScanResult r = await runScanAsync(
    ScanOptions(
      root: root,
      paths: paths,
      config: configFor(root, c),
      jobs: c.jobs,
      useCache: c.useCache && useCache,
      useGitignore: c.useGitignore,
      progress: c.progress,
      // The caller's token wins; otherwise the command-wide one.
      cancel: cancel ?? c.cancel,
    ),
    c.catalog,
  );
  if (r.cancelled) {
    c.progress.done(<String, dynamic>{
      'cancelled': true,
      'signal': r.cancelReason,
      'files': r.filesScanned,
    });
    return WowScan(
      <Map<String, dynamic>>[],
      r.filesScanned,
      r.errors,
      cancelCode: r.cancelReason == 'SIGINT' ? 130 : 143,
    );
  }
  for (final String e in r.errors) {
    c.err.writeln('warning: $e');
  }
  c.progress.done(<String, dynamic>{
    'files': r.filesScanned,
    'findings': r.findings.length,
  });
  return WowScan(
    <Map<String, dynamic>>[for (final m.Finding f in r.findings) f.toJson()],
    r.filesScanned,
    r.errors,
  );
}

/// Duplicate / near-duplicate findings (what `dupes` reports) as maps.
Future<List<Map<String, dynamic>>> findDuplicates(
  RunContext c, {
  required String root,
}) async {
  final ScanConfig cfg = configFor(root, c);
  final List<String> files = walkDartFiles(
    root: root,
    starts: <String>[root],
    excludes: GlobSet(<String>[
      ...defaultCloneExcludes,
      ...cfg.exclude,
      if (cfg.lowPriorityMode != 'normal') ...cfg.lowPriority,
    ]),
    useGitignore: c.useGitignore,
    // Honour the opt-in worktree exclusion from config.
    excludeWorktrees: cfg.excludeWorktrees,
  );
  return CloneRunner(jobs: c.jobs).run(
    root: root,
    files: files,
    isCancelled: () => c.cancel?.isCancelled ?? false,
  );
}

/// Project Dart files (paths relative to [root], `/` separated), honouring the
/// config's include/exclude exactly like `scan` does.
List<String> projectDartFiles(
  String root,
  ScanConfig cfg, {
  bool useGitignore = true,
}) {
  final List<String> starts = <String>[];
  if (cfg.include.isNotEmpty) {
    for (final String inc in cfg.include) {
      // Includes that do not exist are skipped rather than reported.
      if (Directory(p.join(root, inc)).existsSync() ||
          File(p.join(root, inc)).existsSync()) {
        starts.add(inc);
      }
    }
  } else {
    starts.add(root);
  }
  final List<String> found = walkDartFiles(
    root: root,
    starts: starts,
    excludes: GlobSet(cfg.exclude),
    useGitignore: useGitignore,
    excludeWorktrees: cfg.excludeWorktrees,
  );
  return <String>[
    for (final String f in found)
      p.isAbsolute(f)
          ? p.relative(f, from: root).replaceAll(r'\', '/')
          : f.replaceAll(r'\', '/'),
  ]..sort();
}

/// Reads [files] (relative to [root]) into path -> text; unreadable files are skipped.
Map<String, String> readSources(String root, Iterable<String> files) {
  final Map<String, String> out = <String, String>{};
  for (final String f in files) {
    try {
      out[f] = File(p.join(root, f)).readAsStringSync();
    } on Object {
      continue;
    }
  }
  return out;
}

/// Number of lines in [text] (a trailing newline does not add one).
int lineCount(String text) {
  if (text.isEmpty) return 0;
  final int n = '\n'.allMatches(text).length;
  return text.endsWith('\n') ? n : n + 1;
}

/// Parses a findings document: the contract object (`findings` key), a bare
/// JSON array, or JSON Lines.
List<Map<String, dynamic>> parseFindingsText(String text) {
  final String t = text.trim();
  if (t.isEmpty) return <Map<String, dynamic>>[];
  if (t.startsWith('[') || (t.startsWith('{') && !t.contains('\n{'))) {
    final Object? j = jsonDecode(t);
    final Object? list = j is Map ? j['findings'] : j;
    if (list is! List) throw const FormatException('expected a findings array');
    return <Map<String, dynamic>>[
      for (final Object? e in list)
        if (e is Map<String, dynamic>) e,
    ];
  }
  return <Map<String, dynamic>>[
    for (final String l in const LineSplitter().convert(t))
      if (l.trim().isNotEmpty) jsonDecode(l) as Map<String, dynamic>,
  ];
}

/// Findings of the last `scan` run recorded under `<root>/.saropa/scan/`, or null.
List<Map<String, dynamic>>? lastRunFindings(String root) {
  final String? text = readStateText(root, 'last_run.json');
  if (text == null) return null;
  try {
    return parseFindingsText(text);
  } on Object {
    return null;
  }
}

/// Contract JSON document for [findings] (what `fix --from-findings` consumes).
Map<String, dynamic> findingsDocument(
  List<Map<String, dynamic>> findings, {
  required String root,
  int filesScanned = 0,
}) {
  final Map<String, dynamic> doc = toJsonDocument(
    <m.Finding>[],
    root: root,
    filesScanned: filesScanned,
  );
  final Map<String, int> byRule = <String, int>{};
  int fixable = 0;
  for (final Map<String, dynamic> f in findings) {
    byRule.update('${f['ruleId']}', (int v) => v + 1, ifAbsent: () => 1);
    if (f['fix'] != null) fixable++;
  }
  doc['summary'] = <String, dynamic>{
    'total': findings.length,
    'filesScanned': filesScanned,
    'fixable': fixable,
    'bySeverity': <String, dynamic>{'info': findings.length},
    'byRule': byRule,
  };
  doc['findings'] = findings;
  return doc;
}

/// Catalog member names (`orEmpty` from `StringExt.orEmpty`) used to count
/// already-adopted util call sites.
Set<String> catalogMemberNames(List<CatalogEntry> catalog) => <String>{
      for (final CatalogEntry e in catalog)
        if (e.util.isNotEmpty &&
            RegExp(r'^[A-Za-z_]\w*$').hasMatch(e.util.split('.').last))
          e.util.split('.').last,
    };

/// Writes [text] to [path] atomically, creating parent directories. [path]
/// must come from [underRoot] (validated: inside the project, no symlinks);
/// a symlink at the destination is refused.
void writeText(String path, String text) {
  Directory(p.dirname(path)).createSync(recursive: true);
  atomicWrite(path, utf8.encode(text));
}

/// Resolves [path] against [root] and verifies that the real path stays inside
/// the project root without traversing any symlink component (the state dir
/// `.saropa/scan` included). Throws [UnsafePathException] (a
/// [FileSystemException]) for absolute / `..` paths that leave the root and for
/// symlinked components.
String underRoot(String root, String path) => safeProjectPath(root, path);

/// Like [underRoot] but for an output path the user typed on the command line: an
/// explicit absolute path outside the project is allowed (see [userOutputPath]).
String userOutput(String root, String path) => userOutputPath(root, path);
