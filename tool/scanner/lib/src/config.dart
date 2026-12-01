/// `saropa_scan.yaml` configuration.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

const String configFileName = 'saropa_scan.yaml';

const List<String> defaultExcludes = <String>[
  '.dart_tool/**',
  '**/.dart_tool/**',
  'build/**',
  '**/build/**',
  '.saropa_scan/**',
  '**/*.g.dart',
  '**/*.freezed.dart',
  '**/*.mocks.dart',
];

/// Parsed project configuration.
class ScanConfig {
  const ScanConfig({
    this.include = const <String>[],
    this.exclude = defaultExcludes,
    this.severities = const <String, String>{},
    this.ignoreRules = const <String>{},
    this.minConfidence = 0.0,
    this.failOn = 'info',
    this.catalogDirs = const <String>[],
  });

  /// Empty include means every `.dart` file under the scan path.
  final List<String> include;
  final List<String> exclude;

  /// ruleId -> `info` | `warning` | `off`.
  final Map<String, String> severities;
  final Set<String> ignoreRules;
  final double minConfidence;

  /// `info`, `warning` or `none`.
  final String failOn;
  final List<String> catalogDirs;

  static ScanConfig load(String root, {String? path}) {
    final f = File(path ?? p.join(root, configFileName));
    if (!f.existsSync()) return const ScanConfig();
    final doc = loadYaml(f.readAsStringSync());
    if (doc is! YamlMap) return const ScanConfig();
    List<String> strs(dynamic v) => v is YamlList ? v.map((e) => '$e').toList() : <String>[];
    final sev = <String, String>{};
    final rawSev = doc['severities'];
    if (rawSev is YamlMap) {
      rawSev.forEach((k, v) => sev['$k'] = '$v');
    }
    return ScanConfig(
      include: strs(doc['include']),
      exclude: <String>[...defaultExcludes, ...strs(doc['exclude'])],
      severities: sev,
      ignoreRules: strs(doc['ignore']).toSet(),
      minConfidence: ((doc['minConfidence'] as num?) ?? 0).toDouble(),
      failOn: (doc['failOn'] as String?) ?? 'info',
      catalogDirs: strs(doc['catalog']),
    );
  }
}

/// Template written by `saropa_scan init`.
const String initTemplate = '''# saropa_scan configuration
# Paths are relative to this file. Globs: * (no /), ** (any), ?
include:
  - lib
  - bin
exclude:
  - "**/generated/**"
# Per-rule severity: info | warning | off
severities:
  # string.orEmpty: off
  deprecated.nullPromotion: warning
# Rule ids to ignore entirely
ignore: []
# Findings below this confidence are hidden (0.0 - 1.0)
minConfidence: 0.0
# Exit code 1 when a finding at or above this severity exists: info | warning | none
failOn: info
# Extra catalog directories (JSON files in the same format as assets/catalog)
catalog: []
''';

/// Converts a glob to a RegExp matching `/`-separated relative paths.
RegExp globToRegExp(String glob) {
  final sb = StringBuffer('^');
  var g = glob.replaceAll('\\', '/');
  if (g.startsWith('./')) g = g.substring(2);
  for (var i = 0; i < g.length; i++) {
    final c = g[i];
    if (c == '*') {
      if (i + 1 < g.length && g[i + 1] == '*') {
        i++;
        if (i + 1 < g.length && g[i + 1] == '/') {
          i++;
          sb.write('(?:.*/)?');
        } else {
          sb.write('.*');
        }
      } else {
        sb.write('[^/]*');
      }
    } else if (c == '?') {
      sb.write('[^/]');
    } else if (RegExp(r'[.+^${}()|\[\]\\]').hasMatch(c)) {
      sb.write('\\$c');
    } else {
      sb.write(c);
    }
  }
  sb.write(r'$');
  return RegExp(sb.toString());
}

/// True when [rel] matches any glob in [globs] (a bare directory matches its subtree).
bool matchesAny(String rel, Iterable<String> globs) {
  for (final g in globs) {
    if (globToRegExp(g).hasMatch(rel)) return true;
    final dir = g.endsWith('/') ? g : '$g/';
    if (!g.contains('*') && rel.startsWith(dir)) return true;
  }
  return false;
}
