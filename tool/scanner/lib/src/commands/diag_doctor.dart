/// `saropa_scan doctor`: environment, catalog, config, excludes and cache health.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../cache.dart';
import '../catalog/catalog.dart';
import '../catalog/util_version.dart';
import '../config.dart';
import '../libmatch/libmatch.dart' show installedUtilsLib, prebuiltIndexName;
import '../libmatch/util_index_builder.dart' show libIndexVersion;
import '../discovery.dart';
import '../explain/explain.dart';
import '../governor/governor.dart';
import '../json_access.dart';
import '../runner_api.dart';
import 'diag_common.dart';
import '../state_dir.dart';

/// Requirements of this repository (saropa_dart_utils) for adopters. Read from
/// its pubspec when it can be located, else these built-in defaults apply.
const String _utilsSdkMin = '3.13.0';
const bool _utilsNeedsFlutter = true;
const String _utilsVersionFallback = '2.0.0';

/// One doctor line: [status] is `ok`, `warn` or `fail`.
class DoctorCheck {
  DoctorCheck(
    this.id,
    this.status,
    this.summary, {
    this.hint,
    this.data = const <String, dynamic>{},
  });
  final String id;
  final String status;
  final String summary;
  final String? hint;
  final Map<String, dynamic> data;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'status': status,
        'summary': summary,
        if (hint != null) 'hint': hint,
        if (data.isNotEmpty) 'data': data,
      };
}

class DoctorCommand implements SubcommandRunner {
  @override
  String get name => 'doctor';
  @override
  String get description =>
      'Check the environment, catalog, config, excludes and cache';

  @override
  void configure(ArgParser parser) {
    addDiagFlags(parser);
    parser.addOption(
      'why-skipped',
      help:
          'Explain why one path is skipped by discovery (path relative to the root)',
    );
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final rootOpt = args['root'] as String?;
    final root = rootOpt != null ? p.normalize(p.absolute(rootOpt)) : c.root;
    final cfgFile = ScanConfig.load(root);
    final cfg = p.equals(root, c.root) ? c.config : cfgFile;
    final checks = <DoctorCheck>[];
    if (!Directory(root).existsSync()) {
      c.err.writeln('Path not found: $root');
      return 2;
    }
    checks.add(_sdk(root));
    checks.add(_packageConfig(root));
    checks.add(await _catalog(c, cfg, root));
    checks.add(_config(root, cfg, cfgFile));
    checks.add(_excludes(root, cfg, c.useGitignore));
    checks.add(_lowPriority(root, cfg));
    checks.add(_cache(root, c, cfg));
    checks.add(_lastRun(root));
    checks.add(_versions(root));
    final libIdx = await _libindex(root);
    checks.add(libIdx.check);
    final projectUtil = detectProjectUtilVersion(root);
    final catalogUtil = await catalogUtilVersion();
    final libUtil = libIdx.utilVersion;
    // Suggestions come from the catalog / index built for these util versions; the
    // project is compatible when it is at least as new (null = cannot tell).
    final newest =
        <String?>[catalogUtil, libUtil].whereType<String>().fold<String?>(
              null,
              (a, b) => a == null || (compareVersions(b, a) ?? 0) > 0 ? b : a,
            );
    final bool? compatible = projectUtil.version == null || newest == null
        ? null
        : (compareVersions(projectUtil.version, newest) ?? 0) >= 0;
    checks.add(_environment(root, c));
    checks.add(await _governance(root));
    final why = args['why-skipped'] as String?;
    if (why != null) checks.add(_whySkipped(root, cfg, why, c.useGitignore));

    final blockers = checks.where((k) => k.status == 'fail').length;
    final warns = checks.where((k) => k.status == 'warn').length;
    if (args['json'] == true) {
      writeJson(c.out, <String, dynamic>{
        'version': 1,
        'root': root,
        'scanner': scannerVersion,
        'ok': blockers == 0,
        'blockers': blockers,
        'warnings': warns,
        'projectUtilVersion': projectUtil.version,
        'projectUtilSource': projectUtil.source,
        'catalogUtilVersion': catalogUtil,
        'libindexUtilVersion': libUtil,
        'compatible': compatible,
        // Grouped form read by the extension.
        'versions': <String, dynamic>{
          'scanner': scannerVersion,
          'catalogTarget': catalogUtil,
          'catalogUtilVersion': catalogUtil,
          'projectUtilVersion': projectUtil.version,
          'projectUtilSource': projectUtil.source,
          'libindexUtilVersion': libUtil,
          'compatible': compatible,
        },
        'checks': <Map<String, dynamic>>[for (final k in checks) k.toJson()],
      });
    } else {
      c.out.writeln('saropa_scan doctor  (root $root)');
      for (final k in checks) {
        c.out.writeln('[${k.status.padRight(4)}] ${k.id}: ${k.summary}');
        for (final l in _detailLines(k)) {
          c.out.writeln('         $l');
        }
        if (k.hint != null && k.status != 'ok')
          c.out.writeln('         fix: ${k.hint}');
      }
      c.out.writeln(
        'saropa_dart_utils: project ${projectUtil.version ?? 'none'} (${projectUtil.source}), catalog built for '
        '${catalogUtil ?? 'unknown'}, library index built for ${libUtil ?? 'unknown'}; '
        'compatible: ${compatible ?? 'unknown'}',
      );
      c.out.writeln('$blockers blocker(s), $warns warning(s)');
    }
    return blockers == 0 ? 0 : 2;
  }
}

List<String> _detailLines(DoctorCheck k) {
  final d = k.data['lines'];
  return d is List ? d.map((e) => '$e').toList() : const <String>[];
}

// --- sdk ------------------------------------------------------------------

final RegExp _ver = RegExp(r'(\d+)\.(\d+)(?:\.(\d+))?');

List<int>? _parseVer(String? s) {
  final m = s == null ? null : _ver.firstMatch(s);
  if (m == null) return null;
  // tryParse: overflowing digit groups mean an unparseable version -> null.
  final major = int.tryParse(m.group(1) ?? '');
  final minor = int.tryParse(m.group(2) ?? '');
  final patch = int.tryParse(m.group(3) ?? '0');
  if (major == null || minor == null || patch == null) return null;
  return <int>[major, minor, patch];
}

int _cmp(List<int> a, List<int> b) {
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i].compareTo(b[i]);
  }
  return 0;
}

/// (min, max exclusive) of a pubspec sdk constraint; either may be null.
(List<int>?, List<int>?) _range(String c) {
  final caret = RegExp(r'\^\s*(\d+\.\d+(?:\.\d+)?)').firstMatch(c);
  if (caret != null) {
    final v = _parseVer(caret.group(1))!;
    return (v, <int>[v[0] + 1, 0, 0]);
  }
  final lo = RegExp(r'>=?\s*(\d+\.\d+(?:\.\d+)?)').firstMatch(c);
  final hi = RegExp(r'<=?\s*(\d+\.\d+(?:\.\d+)?)').firstMatch(c);
  return (_parseVer(lo?.group(1)), _parseVer(hi?.group(1)));
}

YamlMap? _readYaml(String path) {
  try {
    final f = File(path);
    if (!f.existsSync() || f.lengthSync() > maxConfigBytes) return null;
    final y = loadYaml(f.readAsStringSync());
    return y is YamlMap ? y : null;
  } on Object {
    return null;
  }
}

DoctorCheck _sdk(String root) {
  final running = _parseVer(Platform.version.split(' ').first)!;
  final runStr = running.join('.');
  final pub = _readYaml(p.join(root, 'pubspec.yaml'));
  final lines = <String>['running Dart $runStr'];
  if (pub == null) {
    return DoctorCheck(
      'sdk',
      'warn',
      'Dart $runStr; no readable pubspec.yaml in the root',
      hint: 'run from (or pass) a Dart project directory',
      data: <String, dynamic>{'dart': runStr, 'lines': lines},
    );
  }
  final env = pub['environment'];
  final sdk = env is YamlMap ? env['sdk']?.toString() : null;
  var status = 'ok';
  var summary = 'Dart $runStr';
  String? hint;
  if (sdk == null) {
    status = 'warn';
    summary += '; pubspec has no environment.sdk';
  } else {
    final (lo, hi) = _range(sdk);
    summary += ', project constraint "$sdk"';
    if (lo != null && _cmp(running, lo) < 0 ||
        hi != null && _cmp(running, hi) >= 0) {
      status = 'warn';
      hint =
          'the running Dart does not satisfy the project constraint; use a matching SDK';
    }
  }
  // Adoption: can the project take saropa_dart_utils?
  // Local binding so the YamlMap test promotes; jsonOpt avoids a raw index.
  final deps = pub['dependencies'];
  final flutterDep =
      deps is YamlMap && jsonOpt<Object>(deps, 'flutter') != null;
  final (lo, hi) = sdk == null ? (null, null) : _range(sdk);
  final need = _parseVer(_utilsSdkMin)!;
  final adopt = <String>[];
  if (hi != null && _cmp(hi, need) <= 0)
    adopt.add(
      'project SDK upper bound <${hi.join('.')} is below the required >=$_utilsSdkMin',
    );
  if (lo != null && _cmp(lo, need) < 0) {
    adopt.add(
      'project SDK minimum ${lo.join('.')} is below $_utilsSdkMin; adopting saropa_dart_utils raises it',
    );
  }
  if (_utilsNeedsFlutter && !flutterDep)
    adopt.add(
      'saropa_dart_utils depends on Flutter; this project has no flutter dependency',
    );
  lines.add(
    adopt.isEmpty
        ? 'adoption of saropa_dart_utils: possible'
        : 'adoption of saropa_dart_utils: ${adopt.join('; ')}',
  );
  if (adopt.isNotEmpty && status == 'ok') {
    status = 'warn';
    hint =
        'fixes import saropa_dart_utils, so the project must meet its SDK/Flutter requirements';
  }
  return DoctorCheck(
    'sdk',
    status,
    summary,
    hint: hint,
    data: <String, dynamic>{
      'dart': runStr,
      'constraint': sdk,
      'flutterDependency': flutterDep,
      'adoptionBlockers': adopt,
      'lines': lines,
    },
  );
}

// --- package_config -----------------------------------------------------------

DoctorCheck _packageConfig(String root) {
  final pc = File(p.join(root, '.dart_tool', 'package_config.json'));
  if (!pc.existsSync()) {
    return DoctorCheck(
      'package_config',
      'warn',
      '.dart_tool/package_config.json not found',
      hint:
          'run `dart pub get` (or flutter pub get); needed only for --resolve type checks',
    );
  }
  final stale = <String>[];
  for (final n in <String>['pubspec.lock', 'pubspec.yaml']) {
    final f = File(p.join(root, n));
    if (f.existsSync() && f.lastModifiedSync().isAfter(pc.lastModifiedSync()))
      stale.add(n);
  }
  return DoctorCheck(
    'package_config',
    stale.isEmpty ? 'ok' : 'warn',
    stale.isEmpty
        ? 'found ${p.relative(pc.path, from: root)}'
        : 'found but older than ${stale.join(', ')}',
    hint: stale.isEmpty ? null : 'run `dart pub get`',
    data: <String, dynamic>{'path': pc.path, 'stale': stale},
  );
}

// --- catalog ------------------------------------------------------------------

Future<DoctorCheck> _catalog(RunContext c, ScanConfig cfg, String root) async {
  final lines = <String>[];
  final envDir = Platform.environment['SAROPA_SCAN_CATALOG'];
  Directory? dir;
  try {
    dir = await defaultCatalogDir();
  } on Object catch (e) {
    lines.add('could not locate the catalog directory: $e');
  }
  var source = envDir != null && envDir.isNotEmpty
      ? 'env SAROPA_SCAN_CATALOG'
      : 'package assets';
  var diskEntries = 0;
  var diskMatchable = 0;
  final versions = <String>{};
  String? error;
  if (dir != null && dir.existsSync()) {
    try {
      final list = loadCatalog(dir);
      diskEntries = list.length;
      diskMatchable = list.where((e) => e.isMatchable).length;
      for (final f in dir.listSync().whereType<File>().where(
            (f) => f.path.endsWith('.json'),
          )) {
        try {
          final j = jsonDecode(f.readAsStringSync());
          if (j is Map && j['version'] != null) versions.add('${j['version']}');
        } on Object {
          // counted by loadCatalog error path below
        }
      }
    } on Object catch (e) {
      error = '$e';
    }
  }
  final used = c.catalog.length;
  final usedMatchable = c.catalog.where((e) => e.isMatchable).length;
  lines
    ..add(
      'disk: ${dir?.path ?? '(unknown)'} [$source] ${dir != null && dir.existsSync() ? '$diskEntries entries, $diskMatchable matchable' : 'missing'}',
    )
    ..add(
      'format version: ${versions.isEmpty ? 'unknown' : versions.join(', ')}',
    )
    // The embedded (compiled-in) catalog loader is owned by another workstream;
    // doctor reports only what the public loader API in catalog.dart exposes.
    ..add(
      'embedded: not reported (no public embedded-catalog API in this build)',
    )
    ..add(
      'in use this run: $used entries, $usedMatchable matchable${cfg.catalogDirs.isEmpty ? '' : ' (+ config catalog dirs: ${cfg.catalogDirs.join(', ')})'}',
    );
  if (error != null) {
    return DoctorCheck(
      'catalog',
      'fail',
      'catalog failed to load: $error',
      hint: 'fix the JSON in the catalog directory or set SAROPA_SCAN_CATALOG',
      data: <String, dynamic>{'lines': lines, 'error': error},
    );
  }
  if (used == 0) {
    return DoctorCheck(
      'catalog',
      'fail',
      'catalog is empty or not found',
      hint: 'set SAROPA_SCAN_CATALOG or pass --catalog-dir',
      data: <String, dynamic>{'lines': lines},
    );
  }
  return DoctorCheck(
    'catalog',
    'ok',
    '$used entries ($usedMatchable matchable) from $source',
    data: <String, dynamic>{
      'dir': dir?.path,
      'source': source,
      'diskEntries': diskEntries,
      'diskMatchable': diskMatchable,
      'embeddedEntries': null,
      'inUse': used,
      'inUseMatchable': usedMatchable,
      'formatVersions': versions.toList(),
      'lines': lines,
    },
  );
}

// --- resource governance ------------------------------------------------------

Future<DoctorCheck> _governance(String root) async {
  try {
    final g = await Governor().describe(root);
    final plan = g['plan'];
    final reasons = plan is Map && plan['reasons'] is List
        ? (plan['reasons'] as List).map((e) => '$e').toList()
        : const <String>[];
    final analyzers = g['analyzers'];
    final busy = analyzers is Map && analyzers['busy'] == true;
    return DoctorCheck(
      'governance',
      busy || reasons.isNotEmpty ? 'warn' : 'ok',
      busy || reasons.isNotEmpty
          ? 'scans will be throttled: ${reasons.join('; ')}'
          : 'no other scan or analyzer is competing for the machine',
      hint: busy
          ? 'a Dart analysis or saropa_lints run is busy: scans run at a reduced rate (or use --defer-if-busy N)'
          : null,
      data: <String, dynamic>{
        ...g,
        'lines': <String>[for (final r in reasons) r],
      },
    );
  } on Object catch (e) {
    return DoctorCheck(
      'governance',
      'warn',
      'could not sample the machine: $e',
    );
  }
}

// --- library index ----------------------------------------------------------------

class _LibIndexInfo {
  _LibIndexInfo(this.check, this.utilVersion);
  final DoctorCheck check;
  final String? utilVersion;
}

Future<_LibIndexInfo> _libindex(String root) async {
  String? where;
  String? text;
  try {
    final f = File(p.join((await defaultCatalogDir()).path, prebuiltIndexName));
    if (f.existsSync()) {
      where = f.path;
      text = f.readAsStringSync();
    }
  } on Object {
    // fall through to the embedded copy
  }
  if (text == null) {
    text = builtinCatalogTexts()[prebuiltIndexName];
    if (text != null) where = 'embedded in the executable';
  }
  if (text == null) {
    final installed = installedUtilsLib(root);
    return _LibIndexInfo(
      DoctorCheck(
        'libindex',
        'warn',
        'no prebuilt library index',
        hint: installed == null
            ? 'run `saropa_scan catalog --refresh` (writes assets/catalog/$prebuiltIndexName) or add saropa_dart_utils to the project'
            : 'it will be built on the fly from $installed on every cold start; run `saropa_scan catalog --refresh` to prebuild it',
        data: <String, dynamic>{'present': false, 'installedLib': installed},
      ),
      null,
    );
  }
  try {
    final j = jsonDecode(text) as Map<String, dynamic>;
    final v = j['utilVersion'] as String?;
    final n = (j['members'] as List<dynamic>? ?? const <dynamic>[]).length;
    final fmt = j['version'];
    final stale = fmt != libIndexVersion;
    return _LibIndexInfo(
      DoctorCheck(
        'libindex',
        stale ? 'warn' : 'ok',
        '$n members, built for saropa_dart_utils ${v ?? 'unknown'} ($where)',
        hint: stale
            ? 'index format $fmt is not $libIndexVersion: run `saropa_scan catalog --refresh`'
            : null,
        data: <String, dynamic>{
          'present': true,
          'path': where,
          'members': n,
          'format': fmt,
          'utilVersion': v,
        },
      ),
      v,
    );
  } on Object catch (e) {
    return _LibIndexInfo(
      DoctorCheck(
        'libindex',
        'warn',
        'library index unreadable: $e',
        hint: 'run `saropa_scan catalog --refresh`',
        data: <String, dynamic>{'present': true, 'path': where},
      ),
      null,
    );
  }
}

// --- merged config ---------------------------------------------------------------

DoctorCheck _config(String root, ScanConfig cfg, ScanConfig fileCfg) {
  final file = File(p.join(root, configFileName));
  final fileKeys = <String, int>{};
  String? parseError;
  if (file.existsSync()) {
    try {
      final y = loadYaml(file.readAsStringSync());
      if (y is YamlMap) {
        for (final k in y.nodes.keys) {
          fileKeys['${(k as YamlNode).value}'] = k.span.start.line + 1;
        }
      }
    } on Object catch (e) {
      parseError = '$e'.split('\n').first;
    }
  }
  String src(String key) => fileKeys.containsKey(key)
      ? '$configFileName:${fileKeys[key]}'
      : 'default';
  final cliExtra =
      cfg.exclude.where((g) => !fileCfg.exclude.contains(g)).toList();
  final merged = mergeWithProvenance(<(String, Map<String, Object?>)>[
    (
      'default',
      <String, Object?>{
        'include': const <String>[],
        'exclude': defaultExcludes,
        'severities': const <String, String>{},
        'ignore': const <String>[],
        'minConfidence': 0.0,
        'failOn': 'info',
        'catalog': const <String>[],
        'lowPriority': defaultLowPriority,
        'lowPriorityMode': 'low',
        'lowPriorityFactor': 0.5,
        'excludeWorktrees': false,
      },
    ),
    (
      configFileName,
      <String, Object?>{
        for (final k in fileKeys.keys)
          k: switch (k) {
            'include' => cfg.include,
            'exclude' => fileCfg.exclude,
            'severities' => cfg.severities,
            'ignore' => cfg.ignoreRules.toList(),
            'minConfidence' => cfg.minConfidence,
            'failOn' => cfg.failOn,
            'catalog' => cfg.catalogDirs,
            'lowPriority' => cfg.lowPriority,
            'lowPriorityMode' => cfg.lowPriorityMode,
            'lowPriorityFactor' => cfg.lowPriorityFactor,
            'excludeWorktrees' => cfg.excludeWorktrees,
            _ => null,
          },
      },
    ),
    if (cliExtra.isNotEmpty)
      ('cli:--exclude', <String, Object?>{'exclude': cfg.exclude}),
  ]);
  final rows = <Map<String, dynamic>>[];
  final lines = <String>[];
  final known = <String>{
    'include',
    'exclude',
    'severities',
    'ignore',
    'minConfidence',
    'failOn',
    'catalog',
    'lowPriority',
    'lowPriorityMode',
    'lowPriorityFactor',
    // Shown like every other key so its value and source are visible.
    'excludeWorktrees',
  };
  for (final k in known.toList()..sort()) {
    final s = merged[k]!;
    var source = s.source;
    if (source == configFileName) source = src(k);
    final v = switch (k) {
      'include' => cfg.include,
      'exclude' =>
        cfg.exclude.length > 4 ? '${cfg.exclude.length} globs' : cfg.exclude,
      'severities' => cfg.severities,
      'ignore' => cfg.ignoreRules.toList()..sort(),
      'minConfidence' => cfg.minConfidence,
      'failOn' => cfg.failOn,
      'catalog' => cfg.catalogDirs,
      'lowPriority' => cfg.lowPriority.length > 4
          ? '${cfg.lowPriority.length} globs'
          : cfg.lowPriority,
      'lowPriorityMode' => cfg.lowPriorityMode,
      'excludeWorktrees' => cfg.excludeWorktrees,
      _ => cfg.lowPriorityFactor,
    };
    rows.add(<String, dynamic>{'key': k, 'value': v, 'source': source});
    lines.add('$k = $v  <- $source');
  }
  final unknown = fileKeys.keys.where((k) => !known.contains(k)).toList();
  if (unknown.isNotEmpty)
    lines.add('unknown keys ignored: ${unknown.join(', ')}');
  if (parseError != null) {
    return DoctorCheck(
      'config',
      'fail',
      '$configFileName is not valid YAML: $parseError',
      hint: 'fix the YAML syntax',
      data: <String, dynamic>{'lines': lines, 'values': rows},
    );
  }
  return DoctorCheck(
    'config',
    unknown.isEmpty ? 'ok' : 'warn',
    file.existsSync()
        ? '$configFileName found (${fileKeys.length} keys)'
        : 'no $configFileName; using defaults',
    hint: unknown.isEmpty ? null : 'remove or fix the unknown keys',
    data: <String, dynamic>{
      'file': file.existsSync() ? file.path : null,
      'values': rows,
      'unknownKeys': unknown,
      'lines': lines,
    },
  );
}

// --- excludes -----------------------------------------------------------------------

const int _walkCap = 50000;

List<String> _rawDartFiles(String root) {
  final out = <String>[];
  void walk(Directory d) {
    if (out.length >= _walkCap) return;
    List<FileSystemEntity> kids;
    try {
      kids = d.listSync(followLinks: false);
    } on FileSystemException {
      return;
    }
    kids.sort((a, b) => a.path.compareTo(b.path));
    for (final e in kids) {
      final n = p.basename(e.path);
      if (e is Directory) {
        if (n == '.git' || n == 'node_modules') continue;
        walk(e);
      } else if (e is File && n.endsWith('.dart')) {
        out.add(p.posix.joinAll(p.split(p.relative(e.path, from: root))));
      }
    }
  }

  walk(Directory(root));
  return out;
}

DoctorCheck _excludes(String root, ScanConfig cfg, bool useGitignore) {
  final all = _rawDartFiles(root);
  final byGlob = <String, List<String>>{};
  for (final f in all) {
    final g = excludingGlob(
      f,
      cfg.exclude,
      (g, path) => globToRegExp(g).hasMatch(path),
    );
    if (g != null) byGlob.putIfAbsent(g, () => <String>[]).add(f);
  }
  final errs = <String>[];
  final scanned = walkDartFiles(
    root: root,
    starts: <String>[root],
    excludes: GlobSet(cfg.exclude),
    useGitignore: useGitignore,
    // Doctor must count the same files a scan would see.
    excludeWorktrees: cfg.excludeWorktrees,
    errors: errs,
  );
  final byGlobCount = byGlob.values.fold<int>(0, (a, b) => a + b.length);
  final gitignored = (all.length - byGlobCount - scanned.length).clamp(
    0,
    all.length,
  );
  final lines = <String>[
    for (final e in byGlob.entries)
      '`${e.key}` excludes ${e.value.length} file(s), e.g. ${e.value.take(3).join(', ')}',
    if (gitignored > 0)
      '.gitignore (or include filters) exclude about $gitignored file(s)',
  ];
  return DoctorCheck(
    'excludes',
    'ok',
    '${all.length} .dart file(s): ${scanned.length} scanned, $byGlobCount excluded by glob, $gitignored by .gitignore'
        '${all.length >= _walkCap ? ' (walk capped at $_walkCap)' : ''}',
    data: <String, dynamic>{
      'dartFiles': all.length,
      'scanned': scanned.length,
      'excludedByGlob': <String, dynamic>{
        for (final e in byGlob.entries)
          e.key: <String, dynamic>{
            'count': e.value.length,
            'sample': e.value.take(5).toList(),
          },
      },
      'excludedByGitignore': gitignored,
      'lines': lines,
    },
  );
}

DoctorCheck _whySkipped(
  String root,
  ScanConfig cfg,
  String path,
  bool useGitignore,
) {
  final rel = p.posix.joinAll(p.split(p.normalize(path)));
  final g = excludingGlob(
    rel,
    cfg.exclude,
    (g, pth) => globToRegExp(g).hasMatch(pth),
  );
  final low = excludingGlob(
    rel,
    cfg.lowPriority,
    (g, pth) => globToRegExp(g).hasMatch(pth),
  );
  final exists = File(p.join(root, rel)).existsSync();
  final lines = <String>[
    if (!exists) 'file does not exist under the root',
    if (!rel.endsWith('.dart'))
      'not a .dart file: discovery only lists .dart files',
    if (g != null) 'excluded by glob `$g`',
    if (cfg.include.isNotEmpty &&
        !cfg.include.any(
          (i) => rel == i || rel.startsWith(i.endsWith('/') ? i : '$i/'),
        ))
      'outside config include (${cfg.include.join(', ')})',
    if (low != null)
      'low-priority glob `$low`${cfg.lowPriorityMode == 'skip' ? ' with mode skip: not scanned' : ' (still scanned, mode ${cfg.lowPriorityMode})'}',
    if (useGitignore && exists) ...<String>[
      if (!walkDartFiles(
            root: root,
            starts: <String>[root],
            excludes: GlobSet(cfg.exclude),
            useGitignore: true,
            excludeWorktrees: cfg.excludeWorktrees,
            errors: <String>[],
          ).contains(rel) &&
          g == null)
        'not listed by discovery (ignored by .gitignore or include filters)',
    ],
  ];
  return DoctorCheck(
    'why-skipped',
    lines.isEmpty ? 'ok' : 'warn',
    lines.isEmpty
        ? '$rel is discovered and scanned'
        : '$rel is skipped or demoted',
    data: <String, dynamic>{
      'path': rel,
      'excludingGlob': g,
      'lowPriorityGlob': low,
      'lines': lines,
    },
  );
}

// --- low priority -------------------------------------------------------------------------

DoctorCheck _lowPriority(String root, ScanConfig cfg) {
  final dirs = <String>[];
  try {
    for (final e in Directory(root).listSync(followLinks: false)) {
      final n = p.basename(e.path);
      if (e is Directory && !n.startsWith('.')) dirs.add(n);
    }
  } on FileSystemException {
    // unreadable root: reported as empty
  }
  dirs.sort();
  final rows = <Map<String, dynamic>>[];
  final lines = <String>[];
  for (final d in dirs) {
    final probe = '$d/probe.dart';
    final ex = excludingGlob(
      probe,
      cfg.exclude,
      (g, path) => globToRegExp(g).hasMatch(path),
    );
    final low = excludingGlob(
      probe,
      cfg.lowPriority,
      (g, path) => globToRegExp(g).hasMatch(path),
    );
    final cls =
        ex != null ? 'excluded' : (low != null ? 'low-priority' : 'normal');
    rows.add(<String, dynamic>{'folder': d, 'class': cls, 'glob': ex ?? low});
    lines.add('$d/ -> $cls${(ex ?? low) != null ? ' (`${ex ?? low}`)' : ''}');
  }
  return DoctorCheck(
    'low-priority',
    'ok',
    'mode ${cfg.lowPriorityMode}, factor ${cfg.lowPriorityFactor}, ${dirs.length} top-level folder(s)',
    data: <String, dynamic>{
      'mode': cfg.lowPriorityMode,
      'folders': rows,
      'lines': lines,
    },
  );
}

// --- cache ----------------------------------------------------------------------------------

DoctorCheck _cache(String root, RunContext c, ScanConfig cfg) {
  final dir = Directory(p.join(root, stateDirName, 'cache'));
  if (!dir.existsSync()) {
    return DoctorCheck(
      'cache',
      'ok',
      'no cache yet (created by the first scan)',
      data: <String, dynamic>{'exists': false},
    );
  }
  var bytes = 0;
  var corrupt = 0;
  var entries = 0;
  final files = dir.listSync().whereType<File>().toList();
  final schemas = <String>{};
  for (final f in files) {
    bytes += f.lengthSync();
    final m = RegExp(r'^scan-v(\d+)-').firstMatch(p.basename(f.path));
    if (m != null) schemas.add(m.group(1)!);
    if (!f.path.endsWith('.json')) continue;
    try {
      final j = jsonDecode(f.readAsStringSync());
      if (j is Map && j['files'] is Map) entries += (j['files'] as Map).length;
    } on Object {
      corrupt++;
    }
  }
  final cache = ScanCache.open(
    root,
    catalogKey: catalogHash(c.catalog),
    configKey: configHash(cfg, cfg.minConfidence),
  );
  final reuse = cache.length > 0;
  final lines = <String>[
    '${files.length} file(s), ${(bytes / 1024).toStringAsFixed(1)} KiB, $entries cached file entries, schema v${schemas.join(',')} (current v$cacheFormatVersion)',
    reuse
        ? 'current catalog/config/version key ${cache.key} has ${cache.length} entries: next scan reuses them'
        : 'no entries for the current catalog/config/version key ${cache.key}: next scan rebuilds the cache',
  ];
  final stale = schemas.any((s) => s != '$cacheFormatVersion');
  return DoctorCheck(
    'cache',
    corrupt > 0 ? 'warn' : 'ok',
    '${files.length} cache file(s), $entries entries${corrupt > 0 ? ', $corrupt corrupt' : ''}',
    hint: corrupt > 0
        ? 'delete .saropa/scan/cache; it is rebuilt automatically'
        : null,
    data: <String, dynamic>{
      'files': files.length,
      'bytes': bytes,
      'entries': entries,
      'corrupt': corrupt,
      'schemaVersions': schemas.toList(),
      'staleSchema': stale,
      'currentKey': cache.key,
      'currentKeyEntries': cache.length,
      'wouldRebuild': !reuse,
      'lines': lines,
    },
  );
}

// --- last run ---------------------------------------------------------------------------------------

DoctorCheck _lastRun(String root) {
  final f = File(p.join(root, stateDirName, 'last_run.json'));
  if (!f.existsSync())
    return DoctorCheck(
      'last-run',
      'ok',
      'no previous run recorded',
      data: <String, dynamic>{'exists': false},
    );
  try {
    final j = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    final sum = (j['summary'] as Map?) ?? const <String, dynamic>{};
    final s =
        '${j['command']} at ${j['timestamp']}: exit ${j['exitCode']}, ${sum['total']} finding(s), ${sum['filesScanned'] ?? j['filesScanned']} file(s), ${j['elapsedMs']} ms';
    return DoctorCheck(
      'last-run',
      'ok',
      s,
      data: <String, dynamic>{
        'command': j['command'],
        'timestamp': j['timestamp'],
        'exitCode': j['exitCode'],
        'total': sum['total'],
        'elapsedMs': j['elapsedMs'],
        'errors': j['errors'],
      },
    );
  } on Object {
    return DoctorCheck(
      'last-run',
      'warn',
      '$stateDirName/last_run.json is unreadable',
      hint: 'delete it; the next run rewrites it',
    );
  }
}

// --- versions ------------------------------------------------------------------------------------------

String _utilsVersion() {
  try {
    final uri = Isolate.resolvePackageUriSync(
      Uri.parse('package:saropa_scan/saropa_scan.dart'),
    );
    if (uri != null) {
      // <repo>/tool/scanner/lib/saropa_scan.dart -> <repo>/pubspec.yaml
      final y = _readYaml(
        p.normalize(
          p.join(p.dirname(uri.toFilePath()), '..', '..', '..', 'pubspec.yaml'),
        ),
      );
      if (y != null && y['name'] == 'saropa_dart_utils' && y['version'] != null)
        return '${y['version']}';
    }
  } on Object {
    // fall through to the fallback
  }
  return _utilsVersionFallback;
}

DoctorCheck _versions(String root) {
  final lock = _readYaml(p.join(root, 'pubspec.lock'));
  final pkgs = lock?['packages'];
  final entry = pkgs is YamlMap ? pkgs['saropa_dart_utils'] : null;
  final target = _utilsVersion();
  final lines = <String>['scanner $scannerVersion'];
  if (entry is! YamlMap) {
    final hasLock = lock != null;
    lines.add(
      'saropa_dart_utils: not in ${hasLock ? 'pubspec.lock' : 'a pubspec.lock (none found)'}; catalog targets $target',
    );
    return DoctorCheck(
      'versions',
      'ok',
      'saropa_dart_utils not locked in the project (catalog targets $target)',
      data: <String, dynamic>{
        'scanner': scannerVersion,
        'locked': null,
        'catalogTarget': target,
        'lines': lines,
      },
    );
  }
  final v = '${entry['version']}';
  final source = '${entry['source']}';
  final a = _parseVer(v);
  final b = _parseVer(target);
  final skew = a != null && b != null && a[0] != b[0];
  lines.add('saropa_dart_utils $v ($source) locked; catalog targets $target');
  return DoctorCheck(
    'versions',
    skew ? 'warn' : 'ok',
    'saropa_dart_utils $v locked, catalog targets $target',
    hint: skew
        ? 'major version skew: suggested fixes may import APIs that differ in $v'
        : null,
    data: <String, dynamic>{
      'scanner': scannerVersion,
      'locked': v,
      'source': source,
      'catalogTarget': target,
      'skew': skew,
      'lines': lines,
    },
  );
}

// --- environment ------------------------------------------------------------------------------------------

DoctorCheck _environment(String root, RunContext c) {
  var git = false;
  try {
    git = Process.runSync('git', <String>['--version']).exitCode == 0;
  } on Object {
    git = false;
  }
  final gi = File(p.join(root, '.gitignore'));
  final ignored = gi.existsSync() &&
      gi.readAsLinesSync().any(
            (l) => RegExp(r'^/?\.saropa(/scan|_scan)/?\*{0,2}$')
                .hasMatch(l.trim()),
          );
  var writable = false;
  try {
    final d = Directory(p.join(root, stateDirName));
    final base = d.existsSync() ? d : Directory(root);
    final t = File(p.join(base.path, '.doctor_probe_$pid'))
      ..writeAsStringSync('x');
    t.deleteSync();
    writable = true;
  } on Object {
    writable = false;
  }
  final jobs = c.jobs ??
      (Platform.numberOfProcessors > 1 ? Platform.numberOfProcessors - 1 : 1);
  final lines = <String>[
    'git: ${git ? 'available' : 'not found (--changed-since needs it)'}',
    '.gitignore lists .saropa/scan/: $ignored',
    'cache/log directory writable: $writable',
    'jobs: $jobs (${Platform.numberOfProcessors} cores)',
  ];
  final status = !writable
      ? 'fail'
      : (!git || (!ignored && Directory(p.join(root, '.git')).existsSync())
          ? 'warn'
          : 'ok');
  return DoctorCheck(
    'environment',
    status,
    'git ${git ? 'ok' : 'missing'}, writable $writable, jobs $jobs',
    hint: !writable
        ? 'the project directory is read-only: use --no-cache and --no-log'
        : (!ignored
            ? 'add `.saropa/scan/` to .gitignore'
            : (!git ? 'install git' : null)),
    data: <String, dynamic>{
      'git': git,
      'gitignoreHasScanDir': ignored,
      'writable': writable,
      'jobs': jobs,
      'lines': lines,
    },
  );
}
