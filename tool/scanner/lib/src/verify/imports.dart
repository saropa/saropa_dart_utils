/// Import-closure analysis: decides whether a util library can run on the
/// plain Dart VM (no Flutter) and which packages its closure needs.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Result of scanning one util library's transitive imports.
class ImportClosure {
  ImportClosure(this.blockedBy, this.packages);

  /// Non-null when the closure cannot run on the plain Dart VM
  /// (e.g. `package:flutter`, `dart:ui`).
  final String? blockedBy;

  /// Third-party packages imported anywhere in the closure.
  final Set<String> packages;
}

final RegExp _directiveRe = RegExp(r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''', multiLine: true);
const Set<String> _blockedLibs = <String>{'dart:ui', 'dart:html', 'dart:js', 'dart:js_interop', 'dart:js_util'};
const Set<String> _blockedPackages = <String>{'flutter', 'flutter_test', 'material_ui', 'flutter_web_plugins'};

/// Scans the closure of [importUri] (a `package:<pkg>/...` URI of the package
/// rooted at [repoRoot]).
ImportClosure scanClosure(String importUri, String repoRoot, String pkgName) {
  final Set<String> seen = <String>{};
  final Set<String> packages = <String>{};
  String? blocked;
  final List<String> stack = <String>[importUri];
  while (stack.isNotEmpty && blocked == null) {
    final String uri = stack.removeLast();
    if (!seen.add(uri)) continue;
    if (_blockedLibs.contains(uri)) {
      blocked = uri;
      break;
    }
    if (uri.startsWith('dart:')) continue;
    String? path;
    if (uri.startsWith('package:')) {
      final String rest = uri.substring('package:'.length);
      final int slash = rest.indexOf('/');
      final String pkg = slash < 0 ? rest : rest.substring(0, slash);
      if (pkg == pkgName) {
        path = p.join(repoRoot, 'lib', slash < 0 ? '' : rest.substring(slash + 1));
      } else {
        if (_blockedPackages.contains(pkg)) {
          blocked = uri;
          break;
        }
        packages.add(pkg);
        continue;
      }
    } else if (uri.contains(':')) {
      continue;
    } else {
      continue; // relative URIs are resolved below, never queued raw
    }
    final File f = File(path);
    if (!f.existsSync()) {
      blocked = 'missing file ${p.relative(path, from: repoRoot)}';
      break;
    }
    final String src = f.readAsStringSync();
    for (final RegExpMatch m in _directiveRe.allMatches(src)) {
      final String d = m.group(1)!;
      if (d.startsWith('package:') || d.startsWith('dart:')) {
        stack.add(d);
      } else if (!d.contains(':')) {
        final String abs = p.normalize(p.join(p.dirname(path), d));
        final String rel = p.posix.joinAll(p.split(p.relative(abs, from: p.join(repoRoot, 'lib'))));
        stack.add('package:$pkgName/$rel');
      }
    }
  }
  return ImportClosure(blocked, packages);
}

/// Reads the package name from `<repoRoot>/pubspec.yaml`.
String packageName(String repoRoot) {
  final File pub = File(p.join(repoRoot, 'pubspec.yaml'));
  if (pub.existsSync()) {
    final RegExpMatch? m = RegExp(r'^name:\s*(\S+)', multiLine: true).firstMatch(pub.readAsStringSync());
    if (m != null) return m.group(1)!;
  }
  return p.basename(repoRoot);
}

/// Language version (`major.minor`) a cached package declares via its pubspec
/// `environment: sdk:` lower bound; `3.0` when unknown.
String _languageVersionOf(Directory pkgDir) {
  final File pub = File(p.join(pkgDir.path, 'pubspec.yaml'));
  if (pub.existsSync()) {
    final RegExpMatch? m = RegExp(r'sdk:\s*[' "'" r'"]?\^?>?=?\s*(\d+)\.(\d+)').firstMatch(pub.readAsStringSync());
    if (m != null) return '${m.group(1)}.${m.group(2)}';
  }
  return '3.0';
}

Map<String, Map<String, String>> _readPackageConfig(File cfg, String baseDir) {
  final Map<String, Map<String, String>> out = <String, Map<String, String>>{};
  try {
    final Map<String, dynamic> j = jsonDecode(cfg.readAsStringSync()) as Map<String, dynamic>;
    for (final Object? e in j['packages'] as List<dynamic>) {
      final Map<String, dynamic> m = e! as Map<String, dynamic>;
      String root = m['rootUri'] as String;
      if (!root.startsWith('file:')) root = Uri.directory(p.normalize(p.join(baseDir, root))).toString();
      out[m['name'] as String] = <String, String>{
        'rootUri': root,
        'packageUri': (m['packageUri'] as String?) ?? 'lib/',
        if (m['languageVersion'] != null) 'languageVersion': m['languageVersion'] as String,
      };
    }
  } on Object {
    // unreadable config: treat as empty
  }
  return out;
}

/// Resolves third-party [packages] (and their transitive dependencies) to
/// package_config entries. Order: the repo's own `.dart_tool/package_config.json`
/// (complete), else a throwaway `dart pub get` project built from the repo
/// pubspec constraints (network, then `--offline`), else a pub-cache scan
/// (no transitive deps). Unresolvable packages are returned in `missing`.
Future<({Map<String, Map<String, String>> found, Set<String> missing})> resolvePackages(
  Set<String> packages,
  String repoRoot, {
  bool fetch = true,
  String? dartExe,
}) async {
  if (packages.isEmpty) return (found: <String, Map<String, String>>{}, missing: <String>{});
  final File cfg = File(p.join(repoRoot, '.dart_tool', 'package_config.json'));
  if (cfg.existsSync()) {
    final Map<String, Map<String, String>> all = _readPackageConfig(cfg, p.join(repoRoot, '.dart_tool'));
    if (packages.every(all.containsKey)) return (found: all, missing: <String>{});
  }
  final Directory tmp = Directory.systemTemp.createTempSync('saropa_verify_deps_');
  try {
    final File rootPub = File(p.join(repoRoot, 'pubspec.yaml'));
    final String rootSrc = rootPub.existsSync() ? rootPub.readAsStringSync() : '';
    final StringBuffer y = StringBuffer()
      ..writeln('name: saropa_verify_deps')
      ..writeln('environment:')
      ..writeln('  sdk: ">=3.0.0 <4.0.0"')
      ..writeln('dependencies:');
    for (final String pkg in packages) {
      final RegExpMatch? m = RegExp('^  ${RegExp.escape(pkg)}:\\s*([\\^>=<0-9][^\\s#]*)', multiLine: true).firstMatch(rootSrc);
      y.writeln('  $pkg: ${m != null ? "'${m.group(1)}'" : 'any'}');
    }
    File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync(y.toString());
    final File gen = File(p.join(tmp.path, '.dart_tool', 'package_config.json'));
    for (final List<String> args in <List<String>>[
      if (fetch) <String>['pub', 'get'],
      <String>['pub', 'get', '--offline'],
    ]) {
      try {
        final ProcessResult r = await Process.run(dartExe ?? Platform.resolvedExecutable, args, workingDirectory: tmp.path)
            .timeout(const Duration(minutes: 3));
        if (r.exitCode == 0 && gen.existsSync()) {
          final Map<String, Map<String, String>> got = _readPackageConfig(gen, p.join(tmp.path, '.dart_tool'));
          return (found: got, missing: packages.where((String k) => !got.containsKey(k)).toSet());
        }
      } on Object {
        // try the next strategy
      }
    }
  } finally {
    try {
      tmp.deleteSync(recursive: true);
    } on Object {
      // best effort
    }
  }
  // Last resort: scan the pub cache (no transitive dependencies).
  final Map<String, Map<String, String>> found = <String, Map<String, String>>{};
  final Set<String> missing = <String>{};
  final String home = Platform.environment['HOME'] ?? '';
  final String cache = Platform.environment['PUB_CACHE'] ?? p.join(home, '.pub-cache');
  final Directory hosted = Directory(p.join(cache, 'hosted'));
  for (final String pkg in packages) {
    Directory? best;
    if (hosted.existsSync()) {
      for (final Directory host in hosted.listSync().whereType<Directory>()) {
        final List<Directory> cands = host
            .listSync()
            .whereType<Directory>()
            .where((Directory d) => p.basename(d.path).startsWith('$pkg-'))
            .toList()
          ..sort((Directory a, Directory b) => p.basename(a.path).compareTo(p.basename(b.path)));
        if (cands.isNotEmpty) best = cands.last;
      }
    }
    if (best == null) {
      missing.add(pkg);
    } else {
      found[pkg] = <String, String>{
        'rootUri': Uri.directory(best.path).toString(),
        'packageUri': 'lib/',
        'languageVersion': _languageVersionOf(best),
      };
    }
  }
  return (found: found, missing: missing);
}
