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
    if (f.lengthSync() > maxConfigBytes) {
      stderr.writeln('saropa_scan: ${f.path} is larger than $maxConfigBytes bytes; ignoring it');
      return const ScanConfig();
    }
    final text = f.readAsStringSync();
    // YAML anchors/aliases enable "billion laughs" expansion; configs never need them.
    if (RegExp(r'(?:^|[\s\[,{])[&*][A-Za-z_]', multiLine: true).hasMatch(text)) {
      stderr.writeln('saropa_scan: ${f.path} uses YAML anchors/aliases, which are not allowed; ignoring it');
      return const ScanConfig();
    }
    final doc = loadYaml(text);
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

/// Largest config file read (bytes).
const int maxConfigBytes = 1024 * 1024;

final Map<String, RegExp> _globCache = <String, RegExp>{};

/// Longest glob accepted; longer ones never match (bounded work, no ReDoS).
const int maxGlobLength = 512;

/// Longest path a glob is evaluated against (longer never matches).
const int maxGlobPathLength = 4096;

/// Converts a glob to a RegExp matching `/`-separated relative paths (memoized).
///
/// The returned object answers [RegExp.hasMatch] with a linear-time glob
/// matcher (O(pattern x path), no backtracking), so hostile `.gitignore`/yaml
/// globs such as `**/**/**/x` or `*a*a*a*a*b` cannot trigger catastrophic
/// regex backtracking. Other [RegExp] members use a collapsed, length-capped
/// regular expression.
RegExp globToRegExp(String glob) => _globCache.putIfAbsent(glob, () => _GlobRegExp(glob));

enum _Tk { lit, one, star, dstar, dstarSlash }

class _Token {
  const _Token(this.kind, [this.ch = '']);
  final _Tk kind;
  final String ch;
}

List<_Token>? _tokenize(String glob) {
  if (glob.length > maxGlobLength) return null;
  var g = glob.replaceAll('\\', '/');
  if (g.startsWith('./')) g = g.substring(2);
  final out = <_Token>[];
  for (var i = 0; i < g.length; i++) {
    final c = g[i];
    _Token t;
    if (c == '*') {
      if (i + 1 < g.length && g[i + 1] == '*') {
        i++;
        if (i + 1 < g.length && g[i + 1] == '/') {
          i++;
          t = const _Token(_Tk.dstarSlash);
        } else {
          t = const _Token(_Tk.dstar);
        }
      } else {
        t = const _Token(_Tk.star);
      }
    } else if (c == '?') {
      t = const _Token(_Tk.one);
    } else {
      t = _Token(_Tk.lit, c);
    }
    // Collapse redundant adjacent wildcards.
    if (out.isNotEmpty) {
      final prev = out.last.kind;
      final wild = <_Tk>{_Tk.star, _Tk.dstar, _Tk.dstarSlash};
      if (wild.contains(t.kind) && wild.contains(prev)) {
        if (prev == t.kind) continue; // ** ** , **/ **/ , * *
        if (t.kind == _Tk.dstar || prev == _Tk.dstar) {
          // `**` absorbs neighbouring `*` and `**/` (`(?:.*/)?.*` == `.*`)
          out[out.length - 1] = const _Token(_Tk.dstar);
          continue;
        }
      }
    }
    out.add(t);
  }
  return out;
}

bool _globMatches(List<_Token> tk, String s) {
  if (s.length > maxGlobPathLength) return false;
  final m = tk.length;
  var active = List<bool>.filled(m + 1, false);
  // `**/` may match zero characters only at a segment start (string start or
  // right after a `/`); otherwise `**/test/**` would match `lib/latest/a.dart`.
  void closure(List<bool> a, bool segStart) {
    for (var i = 0; i < m; i++) {
      if (!a[i]) continue;
      final k = tk[i].kind;
      if (k == _Tk.star || k == _Tk.dstar || (k == _Tk.dstarSlash && segStart)) a[i + 1] = true;
    }
  }

  active[0] = true;
  closure(active, true);
  for (var j = 0; j < s.length; j++) {
    final c = s[j];
    final next = List<bool>.filled(m + 1, false);
    var any = false;
    for (var i = 0; i < m; i++) {
      if (!active[i]) continue;
      final t = tk[i];
      switch (t.kind) {
        case _Tk.lit:
          if (t.ch == c) next[i + 1] = any = true;
        case _Tk.one:
          if (c != '/') next[i + 1] = any = true;
        case _Tk.star:
          if (c != '/') next[i] = any = true;
        case _Tk.dstar:
          next[i] = any = true;
        case _Tk.dstarSlash:
          next[i] = any = true;
          if (c == '/') next[i + 1] = true;
      }
    }
    if (!any) return false;
    closure(next, c == '/');
    active = next;
  }
  return active[m];
}

String _globToRegexSource(List<_Token> tk) {
  final sb = StringBuffer('^');
  for (final t in tk) {
    switch (t.kind) {
      case _Tk.star:
        sb.write('[^/]*');
      case _Tk.dstar:
        sb.write('.*');
      case _Tk.dstarSlash:
        sb.write('(?:.*/)?');
      case _Tk.one:
        sb.write('[^/]');
      case _Tk.lit:
        sb.write(RegExp(r'[.+^${}()|\[\]\\]').hasMatch(t.ch) ? '\\${t.ch}' : t.ch);
    }
  }
  sb.write(r'$');
  return sb.toString();
}

/// RegExp facade whose [hasMatch] is a linear-time glob matcher.
class _GlobRegExp implements RegExp {
  _GlobRegExp(this._glob) : _tokens = _tokenize(_glob);
  final String _glob;
  final List<_Token>? _tokens;
  RegExp? _re;

  // An over-long glob compiles to a pattern that can never match.
  RegExp get _regex => _re ??= RegExp(_tokens == null ? r'(?!)' : _globToRegexSource(_tokens));

  @override
  bool hasMatch(String input) {
    final t = _tokens;
    return t != null && _globMatches(t, input);
  }

  @override
  String get pattern => _regex.pattern;
  @override
  bool get isMultiLine => false;
  @override
  bool get isCaseSensitive => true;
  @override
  bool get isUnicode => false;
  @override
  bool get isDotAll => false;
  @override
  RegExpMatch? firstMatch(String input) => hasMatch(input) ? _regex.firstMatch(input) : null;
  @override
  Iterable<RegExpMatch> allMatches(String input, [int start = 0]) => hasMatch(input) ? _regex.allMatches(input, start) : const <RegExpMatch>[];
  @override
  Match? matchAsPrefix(String string, [int start = 0]) => hasMatch(string) ? _regex.matchAsPrefix(string, start) : null;
  @override
  String? stringMatch(String input) => hasMatch(input) ? input : null;
  @override
  String toString() => 'glob($_glob)';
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
