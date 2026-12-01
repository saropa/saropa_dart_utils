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

/// Paths treated as low priority (tests, examples, tooling) by default.
const List<String> defaultLowPriority = <String>[
  'test/**',
  '**/test/**',
  'integration_test/**',
  '**/integration_test/**',
  '**/*_test.dart',
  'example/**',
  '**/example/**',
  'benchmark/**',
  'tool/**',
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
    this.lowPriority = defaultLowPriority,
    this.lowPriorityMode = 'low',
    this.lowPriorityFactor = 0.5,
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

  /// Globs for low-priority code (tests, examples...).
  final List<String> lowPriority;

  /// `skip` (not scanned at all), `low` (reported as info, confidence scaled,
  /// fixes downgraded to review) or `normal` (treated like any other code).
  final String lowPriorityMode;
  final double lowPriorityFactor;

  ScanConfig copyWith({String? lowPriorityMode, List<String>? exclude}) => ScanConfig(
        include: include,
        exclude: exclude ?? this.exclude,
        severities: severities,
        ignoreRules: ignoreRules,
        minConfidence: minConfidence,
        failOn: failOn,
        catalogDirs: catalogDirs,
        lowPriority: lowPriority,
        lowPriorityMode: lowPriorityMode ?? this.lowPriorityMode,
        lowPriorityFactor: lowPriorityFactor,
      );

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
      lowPriority: doc['lowPriority'] is YamlList ? strs(doc['lowPriority']) : defaultLowPriority,
      lowPriorityMode: (doc['lowPriorityMode'] as String?) ?? 'low',
      lowPriorityFactor: ((doc['lowPriorityFactor'] as num?) ?? 0.5).toDouble(),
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
# Tests, examples and tooling are low priority by default. Override the globs here.
# lowPriority: [test/**, example/**]
# skip = don't scan | low = info severity, confidence scaled, fixes need review | normal
lowPriorityMode: low
lowPriorityFactor: 0.5
# Extra catalog directories (JSON files in the same format as assets/catalog)
catalog: []
''';

final Map<String, RegExp> _globCache = <String, RegExp>{};

/// Converts a glob to a RegExp matching `/`-separated relative paths (memoized).
RegExp globToRegExp(String glob) => _globCache.putIfAbsent(glob, () => _buildGlob(glob));

RegExp _buildGlob(String glob) {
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
