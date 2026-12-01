/// Scan engine: file discovery, git filtering, baselines.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'catalog/catalog.dart';
import 'config.dart';
import 'match/matcher.dart';
import 'models.dart';

/// Inputs for [runScan].
class ScanOptions {
  const ScanOptions({
    required this.root,
    this.paths = const <String>[],
    this.config = const ScanConfig(),
    this.minConfidence,
    this.changedSince,
    this.baselinePath,
  });

  final String root;

  /// Files or directories (absolute or relative to [root]); empty = config include / root.
  final List<String> paths;
  final ScanConfig config;
  final double? minConfidence;
  final String? changedSince;
  final String? baselinePath;
}

/// Outcome of a scan.
class ScanResult {
  ScanResult({
    required this.findings,
    required this.filesScanned,
    required this.suppressedByBaseline,
    required this.errors,
    required this.elapsed,
  });

  final List<Finding> findings;
  final int filesScanned;
  final int suppressedByBaseline;
  final List<String> errors;
  final Duration elapsed;
}

/// Runs the catalog scan.
ScanResult runScan(ScanOptions o, List<CatalogEntry> catalog) {
  final sw = Stopwatch()..start();
  final matcher = CatalogMatcher(catalog);
  final errors = <String>[];
  final files = discoverFiles(o, errors);
  final minConf = o.minConfidence ?? o.config.minConfidence;
  final findings = <Finding>[];
  for (final rel in files) {
    try {
      final src = File(p.join(o.root, rel)).readAsStringSync();
      final fileFindings = matcher.scanSource(
        src,
        rel,
        severities: o.config.severities,
        ignoreRules: o.config.ignoreRules,
        minConfidence: minConf,
      );
      if (o.config.lowPriorityMode == 'low' && matchesAny(rel, o.config.lowPriority)) {
        for (final f in fileFindings) {
          final d = _deprioritise(f, o.config.lowPriorityFactor);
          if (d.confidence >= minConf) findings.add(d);
        }
      } else {
        findings.addAll(fileFindings);
      }
    } on FileSystemException catch (e) {
      errors.add('$rel: ${e.message}');
    } on FormatException catch (e) {
      errors.add('$rel: not valid UTF-8 (${e.message})');
    }
  }
  var suppressed = 0;
  var result = findings;
  if (o.baselinePath != null) {
    final base = loadBaseline(o.baselinePath!);
    result = findings.where((f) {
      final hit = base.contains(f.fingerprint);
      if (hit) suppressed++;
      return !hit;
    }).toList();
  }
  sw.stop();
  return ScanResult(
    findings: result,
    filesScanned: files.length,
    suppressedByBaseline: suppressed,
    errors: errors,
    elapsed: sw.elapsed,
  );
}

/// Relative (`/`) paths of the `.dart` files to scan.
List<String> discoverFiles(ScanOptions o, List<String> errors) {
  final root = p.normalize(p.absolute(o.root));
  final found = <String>{};
  void addFile(String abs) {
    final rel = p.posix.joinAll(p.split(p.relative(abs, from: root)));
    if (rel.startsWith('..')) return;
    if (!rel.endsWith('.dart')) return;
    if (matchesAny(rel, o.config.exclude)) return;
    if (o.config.lowPriorityMode == 'skip' && matchesAny(rel, o.config.lowPriority)) return;
    found.add(rel);
  }

  void walk(String path) {
    final abs = p.isAbsolute(path) ? path : p.join(root, path);
    final type = FileSystemEntity.typeSync(abs);
    if (type == FileSystemEntityType.file) {
      addFile(abs);
    } else if (type == FileSystemEntityType.directory) {
      for (final e in Directory(abs).listSync(recursive: true, followLinks: false)) {
        if (e is File) addFile(e.path);
      }
    } else {
      errors.add('Path not found: $path');
    }
  }

  if (o.paths.isNotEmpty) {
    o.paths.forEach(walk);
  } else if (o.config.include.isNotEmpty) {
    for (final inc in o.config.include) {
      if (Directory(p.join(root, inc)).existsSync() || File(p.join(root, inc)).existsSync()) {
        walk(inc);
      }
    }
  } else {
    walk(root);
  }

  var list = found.toList()..sort();
  if (o.changedSince != null) {
    final changed = gitChangedFiles(root, o.changedSince!, errors);
    if (changed != null) list = list.where(changed.contains).toList();
  }
  return list;
}

/// Files changed since [ref] (committed diff + working tree + untracked),
/// relative to [root] with `/` separators; null when git fails.
Set<String>? gitChangedFiles(String root, String ref, List<String> errors) {
  List<String> run(List<String> args) {
    final r = Process.runSync('git', args, workingDirectory: root);
    if (r.exitCode != 0) throw StateError('git ${args.join(' ')}: ${(r.stderr as String).trim()}');
    return (r.stdout as String).split('\n').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
  }

  try {
    final names = <String>{
      ...run(<String>['diff', '--name-only', '--relative', ref]),
      ...run(<String>['ls-files', '--others', '--exclude-standard']),
    };
    return names;
  } on Object catch (e) {
    errors.add('--changed-since failed: $e');
    return null;
  }
}

/// Fingerprints stored in a baseline file.
Set<String> loadBaseline(String path) {
  final f = File(path);
  if (!f.existsSync()) return <String>{};
  final j = jsonDecode(f.readAsStringSync());
  final list = j is Map ? (j['fingerprints'] as List<dynamic>? ?? <dynamic>[]) : (j as List<dynamic>);
  return list.map((e) => '$e').toSet();
}

/// Writes a baseline of [findings].
void writeBaseline(String path, List<Finding> findings) {
  final fps = findings.map((f) => f.fingerprint).toSet().toList()..sort();
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
          'version': 1,
          'fingerprints': fps,
        })}\n');
}

/// Low-priority view of [f]: info severity, scaled confidence, fixes need review.
Finding _deprioritise(Finding f, double factor) {
  final fix = f.fix;
  return Finding(
    kind: f.kind,
    ruleId: f.ruleId,
    file: f.file,
    range: f.range,
    severity: 'info',
    message: '${f.message} (low priority: test/example code)',
    snippet: f.snippet,
    hash: f.hash,
    fix: fix == null || fix.safety != 'safe'
        ? fix
        : Fix(safety: 'review', edits: fix.edits, addImports: fix.addImports),
    related: f.related,
    confidence: f.confidence * factor,
  );
}
