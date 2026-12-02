/// Shared helpers for the diagnostic commands (explain, why-not, explain-cluster, doctor).
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../cli.dart' show findProjectRoot;
import '../config.dart';
import '../normalize/normalize.dart';
import '../runner_api.dart';

/// A `file:line` location as typed by the user.
class FileLine {
  FileLine(this.path, this.line);
  final String path;
  final int line;
}

/// Parses `path:line` (also `path:line:col`; drive letters like `C:\x` are kept).
FileLine? parseFileLine(String s) {
  final m = RegExp(r'^(.*?):(\d+)(?::\d+)?$').firstMatch(s);
  if (m == null) return null;
  // tryParse: an overflowing digit run is not a usable line; null = bad input.
  final line = int.tryParse(m.group(2) ?? '');
  if (line == null || line < 1) return null;
  return FileLine(m.group(1)!, line);
}

/// Resolved project context for a diagnostic target.
class DiagTarget {
  DiagTarget(this.root, this.config, this.file, this.rel);
  final String root;
  final ScanConfig config;
  final String file;
  final String rel;
}

/// Resolves [path] (absolute, relative to cwd or relative to the context root)
/// to a project root, config and `/`-separated relative path.
/// Returns null when the file does not exist.
DiagTarget? resolveTarget(RunContext c, String path, {String? rootOverride}) {
  final candidates = <String>[
    if (p.isAbsolute(path))
      path
    else ...<String>[p.absolute(path), p.join(rootOverride ?? c.root, path)],
  ];
  for (final cand in candidates) {
    if (!File(cand).existsSync()) continue;
    final abs = p.normalize(cand);
    final root = rootOverride != null
        ? p.normalize(p.absolute(rootOverride))
        : findProjectRoot(abs);
    final cfg = p.equals(root, c.root) ? c.config : ScanConfig.load(root);
    final rel = p.posix.joinAll(p.split(p.relative(abs, from: root)));
    return DiagTarget(root, cfg, abs, rel);
  }
  return null;
}

/// Pretty JSON writer shared by `--json` outputs.
void writeJson(StringSink out, Object? doc) =>
    out.writeln(const JsonEncoder.withIndent('  ').convert(doc));

/// Adds `--json` and `--root` flags.
void addDiagFlags(ArgParser parser) {
  parser
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addFlag(
      'json',
      negatable: false,
      help: 'Machine-readable JSON output (used by the VS Code extension)',
    )
    ..addOption(
      'root',
      help:
          'Project root (default: nearest folder with pubspec.yaml / saropa_scan.yaml)',
    );
}

/// Normalises [source] the way the matcher does; null when it cannot be parsed.
NormalizedUnit? tryNormalize(String source) {
  try {
    return normalizeSource(
      source,
      options: const NormalizeOptions(renameLocals: false),
    );
  } on Object {
    return null;
  }
}
