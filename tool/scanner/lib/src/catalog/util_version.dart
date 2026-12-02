/// Which `saropa_dart_utils` version a project uses, which version the catalog
/// and the library index were built for, and since which version a member
/// exists. Everything here is best effort and never throws.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../json_access.dart';
import 'catalog.dart' show builtinCatalogTexts, defaultCatalogDir;

/// File next to the catalog seeds recording what the catalog was built for.
const String catalogMetaName = 'catalog_meta.json';

final RegExp _semver = RegExp(
  r'(\d+)\.(\d+)\.(\d+)(?:[-+]([0-9A-Za-z.\-+]+))?',
);

/// `x.y.z` out of arbitrary text (a constraint, a tag like `v1.2.3`), or null.
String? normalizeVersion(String? s) {
  final m = s == null ? null : _semver.firstMatch(s);
  return m == null ? null : '${m.group(1)}.${m.group(2)}.${m.group(3)}';
}

List<int>? _parts(String? s) {
  final m = s == null ? null : _semver.firstMatch(s);
  if (m == null) return null;
  // tryParse: digit groups can overflow int on absurd versions; null means
  // "does not parse", which compareVersions already treats as unknown.
  final major = int.tryParse(m.group(1) ?? '');
  final minor = int.tryParse(m.group(2) ?? '');
  final patch = int.tryParse(m.group(3) ?? '');
  if (major == null || minor == null || patch == null) return null;
  return <int>[major, minor, patch];
}

/// Compares two versions; null when either does not parse.
int? compareVersions(String? a, String? b) {
  final x = _parts(a), y = _parts(b);
  if (x == null || y == null) return null;
  for (var i = 0; i < 3; i++) {
    if (x[i] != y[i]) return x[i].compareTo(y[i]);
  }
  return 0;
}

/// Largest YAML/text file read here (pubspec, lock, changelog): bigger ones are ignored.
const int _maxReadBytes = 2 * 1024 * 1024;

String? _readCapped(File f) {
  try {
    return f.existsSync() && f.lengthSync() <= _maxReadBytes
        ? f.readAsStringSync()
        : null;
  } on Object {
    return null;
  }
}

/// `version:` of the pubspec in [dir], or null.
String? readPubspecVersion(String dir) {
  try {
    final text = _readCapped(File(p.join(dir, 'pubspec.yaml')));
    if (text == null) return null;
    final m = RegExp(
      r'^version:\s*([^\s#]+)',
      multiLine: true,
    ).firstMatch(text);
    return normalizeVersion(m?.group(1));
  } on Object {
    return null;
  }
}

/// True when [dir] holds the saropa_dart_utils package itself.
bool isUtilPackageDir(String dir) {
  try {
    final f = File(p.join(dir, 'pubspec.yaml'));
    return f.existsSync() &&
        RegExp(
          r'^name:\s*saropa_dart_utils\s*$',
          multiLine: true,
        ).hasMatch(f.readAsStringSync());
  } on Object {
    return false;
  }
}

/// The util package root for a `lib/` directory (its parent), or null.
String? utilPackageRootOfLib(String libDir) {
  final parent = p.dirname(p.normalize(p.absolute(libDir)));
  return isUtilPackageDir(parent) ? parent : null;
}

/// The util version a project resolves to.
class ProjectUtilInfo {
  const ProjectUtilInfo(this.version, this.source, {this.detail = ''});

  /// `x.y.z`, or null when the project does not use the package / unknown.
  final String? version;

  /// `hosted`, `path`, `git`, `workspace`, `melos`, `package_config`, `constraint`, `self` or `none`.
  final String source;
  final String detail;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'version': version,
        'source': source,
        if (detail.isNotEmpty) 'detail': detail,
      };
}

String _depSection(String text) => text;

/// Detects the util version of the project at [root]: `pubspec.lock` (searched
/// upwards for workspaces / melos mono-repos; path, git and hosted sources),
/// then `pubspec_overrides.yaml`, `.dart_tool/package_config.json` and finally
/// the lower bound of the declared constraint.
ProjectUtilInfo detectProjectUtilVersion(String root) {
  try {
    final r = p.normalize(p.absolute(root));
    if (isUtilPackageDir(r))
      return ProjectUtilInfo(readPubspecVersion(r), 'self');
    final workspace = _isWorkspaceMember(r);
    var dir = r;
    for (var i = 0; i < 8; i++) {
      final lock = File(p.join(dir, 'pubspec.lock'));
      if (lock.existsSync()) {
        final info = _fromLock(lock, dir, viaWorkspace: dir != r && workspace);
        if (info != null) return info;
      }
      final up = p.dirname(dir);
      if (up == dir) break;
      dir = up;
    }
    final ov = _fromOverrides(r);
    if (ov != null) return ov;
    final pc = _fromPackageConfig(r);
    if (pc != null) return pc;
    final c = _fromConstraint(r);
    if (c != null) return c;
  } on Object {
    // fall through
  }
  return const ProjectUtilInfo(null, 'none');
}

bool _isWorkspaceMember(String root) {
  try {
    final f = File(p.join(root, 'pubspec.yaml'));
    return f.existsSync() &&
        RegExp(
          r'^resolution:\s*workspace',
          multiLine: true,
        ).hasMatch(f.readAsStringSync());
  } on Object {
    return false;
  }
}

ProjectUtilInfo? _fromLock(
  File lock,
  String lockDir, {
  bool viaWorkspace = false,
}) {
  final text = _readCapped(lock);
  if (text == null) return null;
  final doc = loadYaml(text);
  if (doc is! YamlMap) return null;
  final pk = (doc['packages'] as YamlMap?)?['saropa_dart_utils'];
  if (pk is! YamlMap) return null;
  final source = '${pk['source']}';
  final lockVersion = normalizeVersion('${pk['version']}');
  final desc = pk['description'];
  if (source == 'path' && desc is YamlMap && desc['path'] != null) {
    final rel = desc['relative'] == true;
    final path = '${desc['path']}';
    final dir = p.normalize(
      rel || !p.isAbsolute(path) ? p.join(lockDir, path) : path,
    );
    final v = readPubspecVersion(dir) ?? lockVersion;
    return ProjectUtilInfo(
      v,
      viaWorkspace ? 'workspace' : (_looksMelos(lockDir) ? 'melos' : 'path'),
      detail: dir,
    );
  }
  return ProjectUtilInfo(
    lockVersion,
    viaWorkspace ? 'workspace' : source,
    detail: source == 'git' && desc is YamlMap ? '${desc['url']}' : '',
  );
}

bool _looksMelos(String dir) => File(p.join(dir, 'melos.yaml')).existsSync();

ProjectUtilInfo? _fromOverrides(String root) {
  var dir = root;
  for (var i = 0; i < 4; i++) {
    final f = File(p.join(dir, 'pubspec_overrides.yaml'));
    if (f.existsSync()) {
      final doc = loadYaml(_readCapped(f) ?? '');
      final overrides = doc is YamlMap ? doc['dependency_overrides'] : null;
      final dep = overrides is YamlMap ? overrides['saropa_dart_utils'] : null;
      if (dep is YamlMap && dep['path'] != null) {
        final d = p.normalize(p.join(dir, '${dep['path']}'));
        final v = readPubspecVersion(d);
        if (v != null) return ProjectUtilInfo(v, 'melos', detail: d);
      }
    }
    final up = p.dirname(dir);
    if (up == dir) break;
    dir = up;
  }
  return null;
}

ProjectUtilInfo? _fromPackageConfig(String root) {
  final cfg = File(p.join(root, '.dart_tool', 'package_config.json'));
  if (!cfg.existsSync()) return null;
  final doc = jsonDecode(cfg.readAsStringSync()) as Map<String, dynamic>;
  for (final e in (doc['packages'] as List<dynamic>? ?? const <dynamic>[])) {
    final m = e as Map<String, dynamic>;
    if (m['name'] != 'saropa_dart_utils') continue;
    final dir = Uri.directory(p.dirname(cfg.path))
        .resolve(jsonReq<String>(m, 'rootUri'))
        .toFilePath();
    final v = readPubspecVersion(dir);
    if (v != null)
      return ProjectUtilInfo(v, 'package_config', detail: p.normalize(dir));
  }
  return null;
}

ProjectUtilInfo? _fromConstraint(String root) {
  final f = File(p.join(root, 'pubspec.yaml'));
  if (!f.existsSync()) return null;
  final m = RegExp(
    r'''^\s+saropa_dart_utils:\s*["']?(?:\^|>=)?\s*(\d+\.\d+(?:\.\d+)?)''',
    multiLine: true,
  ).firstMatch(_depSection(f.readAsStringSync()));
  if (m == null) return null;
  final v = normalizeVersion(
    '${m.group(1)}${m.group(1)!.split('.').length == 2 ? '.0' : ''}',
  );
  return ProjectUtilInfo(
    v,
    'constraint',
    detail: 'lower bound of the declared constraint (no pubspec.lock)',
  );
}

// ---------------------------------------------------------------------------
// Catalog / index versions

/// `utilVersion` the catalog was built for: `catalog_meta.json` in [catalogDir]
/// (default: the resolved catalog directory), then the embedded copy.
Future<String?> catalogUtilVersion({String? catalogDir}) async {
  try {
    final dir = catalogDir ?? (await defaultCatalogDir()).path;
    final f = File(p.join(dir, catalogMetaName));
    if (f.existsSync()) {
      final v = (jsonDecode(
        f.readAsStringSync(),
      ) as Map<String, dynamic>)['utilVersion'];
      if (v is String) return v;
    }
  } on Object {
    // fall back to the embedded copy
  }
  try {
    final t = builtinCatalogTexts()[catalogMetaName];
    if (t != null)
      return (jsonDecode(t) as Map<String, dynamic>)['utilVersion'] as String?;
  } on Object {
    // none
  }
  return null;
}

/// Writes `<dir>/catalog_meta.json` for the util package at [pkgRoot].
void writeCatalogMeta(Directory dir, String? pkgRoot) {
  final v = pkgRoot == null ? null : readPubspecVersion(pkgRoot);
  File(p.join(dir.path, catalogMetaName)).writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
          'utilVersion': v,
          'source':
              'written by saropa_scan catalog --refresh from the saropa_dart_utils pubspec.yaml version'
        })}\n',
  );
}

// ---------------------------------------------------------------------------
// Per-member `since`

/// Derives the first util version that shipped a member: the oldest CHANGELOG
/// section that names it, else (non-shallow git checkouts) the first tag
/// containing the commit that added its file, else null.
class SinceResolver {
  SinceResolver(this.pkgRoot) {
    _loadChangelog();
  }

  final String pkgRoot;
  final List<(String version, String body)> _sections = <(String, String)>[];
  final Map<String, String?> _fileCache = <String, String?>{};
  bool? _gitOk;

  void _loadChangelog() {
    try {
      final f = File(p.join(pkgRoot, 'CHANGELOG.md'));
      if (!f.existsSync()) return;
      final text = _readCapped(f) ?? '';
      final heads = RegExp(
        r'^##\s+\[?v?(\d+\.\d+\.\d+)[^\n]*$',
        multiLine: true,
      ).allMatches(text).toList();
      for (var i = 0; i < heads.length; i++) {
        final end = i + 1 < heads.length ? heads[i + 1].start : text.length;
        _sections.add((heads[i].group(1)!, text.substring(heads[i].end, end)));
      }
      // Oldest first.
      _sections.sort((a, b) => compareVersions(a.$1, b.$1) ?? 0);
    } on Object {
      _sections.clear();
    }
  }

  /// [file] is relative to `lib/`.
  String? sinceFor({
    required String container,
    required String name,
    required String file,
  }) {
    if (name.length >= 3) {
      final qualified = container.isEmpty
          ? null
          : RegExp(
              '`[^`]*\\b${RegExp.escape(container)}\\.${RegExp.escape(name)}\\b[^`]*`',
            );
      final plain = RegExp('`[^`]*\\b${RegExp.escape(name)}\\b[^`]*`');
      for (final s in _sections) {
        if ((qualified != null && qualified.hasMatch(s.$2)) ||
            plain.hasMatch(s.$2)) return s.$1;
      }
    }
    return _fileCache.putIfAbsent(file, () => _gitSince(file));
  }

  String? _git(List<String> args) {
    try {
      // The checkout may be untrusted: no fsmonitor / external diff / hooks from its config.
      final r = Process.runSync(
          'git',
          <String>[
            '-c',
            'core.fsmonitor=false',
            '-c',
            'core.hooksPath=/dev/null',
            '-c',
            'diff.external=',
            ...args,
          ],
          workingDirectory: pkgRoot);
      return r.exitCode == 0 ? (r.stdout as String).trim() : null;
    } on Object {
      return null;
    }
  }

  String? _gitSince(String file) {
    _gitOk ??=
        _git(<String>['rev-parse', '--is-shallow-repository']) == 'false';
    if (_gitOk != true) return null;
    final added = _git(<String>[
      'log',
      '--diff-filter=A',
      '--format=%H',
      '--',
      'lib/$file',
    ]);
    if (added == null || added.isEmpty) return null;
    final sha = added.split('\n').last.trim();
    final tags = _git(<String>[
      'tag',
      '--contains',
      sha,
      '--sort=version:refname',
    ]);
    if (tags != null && tags.isNotEmpty)
      return normalizeVersion(tags.split('\n').first);
    final pub = _git(<String>['show', '$sha:pubspec.yaml']);
    final m = pub == null
        ? null
        : RegExp(r'^version:\s*([^\s#]+)', multiLine: true).firstMatch(pub);
    return normalizeVersion(m?.group(1));
  }
}
