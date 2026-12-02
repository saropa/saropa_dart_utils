// Feature 9: incremental scan cache + watch mode. Content-hash keyed, so
// unchanged files (even after `touch` / branch switches) are never rescanned.
// CLI: scan --cache ; watch [path]
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'common.dart';
import '../json_access.dart'; // jsonReq: lint-clean map reads

/// Cache file format version; bump to invalidate everything. Also pass the
/// catalog/tool version as [fingerprint] so rule changes invalidate results.
class IncrementalCache {
  IncrementalCache(this.path, {this.fingerprint = ''});
  final String path;
  final String fingerprint;
  final Map<String, ({String hash, List<Finding> findings})> _files =
      <String, ({String hash, List<Finding> findings})>{};

  static String hashContent(String content) =>
      '${content.length}:${fnv1a64Hex(content)}';

  /// Loads from disk; a missing/corrupt/mismatched cache starts empty.
  void load() {
    _files.clear();
    final File f = File(path);
    if (!f.existsSync()) return;
    try {
      final Map<String, dynamic> j =
          jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      if (j['version'] != 1 || j['fingerprint'] != fingerprint) return;
      jsonReq<Map<String, dynamic>>(j, 'files').forEach((String k, dynamic v) {
        final Map<String, dynamic> m = v as Map<String, dynamic>;
        _files[k] = (
          hash: jsonReq<String>(m, 'hash'),
          findings: jsonReq<List<dynamic>>(m, 'findings').cast<Finding>(),
        );
      });
    } on Object {
      _files.clear();
    }
  }

  void save() {
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode(<String, dynamic>{
          'version': 1,
          'fingerprint': fingerprint,
          'files': <String, dynamic>{
            for (final MapEntry<String, ({String hash, List<Finding> findings})>
                e
                in _files.entries)
              e.key: <String, dynamic>{
                'hash': e.value.hash,
                'findings': e.value.findings,
              },
          },
        }),
      );
  }

  /// Files that currently have cache entries.
  Iterable<String> get knownFiles => _files.keys;

  /// True if [file] with [content] has cached findings.
  bool isFresh(String file, String content) =>
      _files[file]?.hash == hashContent(content);

  /// Cached findings for [file], or null.
  List<Finding>? findingsFor(String file) => _files[file]?.findings;

  void store(String file, String content, List<Finding> findings) {
    _files[file] = (hash: hashContent(content), findings: findings);
  }

  /// Drops entries for files not in [existing]. Returns number removed.
  int prune(Set<String> existing) {
    final List<String> dead = _files.keys
        .where((String k) => !existing.contains(k))
        .toList();
    dead.forEach(_files.remove);
    return dead.length;
  }

  /// Files among [contents] whose content changed (or are new).
  List<String> changed(Map<String, String> contents) => <String>[
    for (final MapEntry<String, String> e in contents.entries)
      if (!isFresh(e.key, e.value)) e.key,
  ];

  /// Scans only changed files with [scanFile] and returns all findings
  /// (cached + fresh) in path order. Reports counts via [stats].
  List<Finding> scanIncremental(
    Map<String, String> contents,
    List<Finding> Function(String file, String content) scanFile, {
    void Function(int rescanned, int reused)? stats,
  }) {
    prune(contents.keys.toSet());
    int re = 0, reused = 0;
    final List<Finding> out = <Finding>[];
    for (final String k in (contents.keys.toList()..sort())) {
      if (!isFresh(k, contents[k]!)) {
        store(k, contents[k]!, scanFile(k, contents[k]!));
        re++;
      } else {
        reused++;
      }
      out.addAll(findingsFor(k)!);
    }
    stats?.call(re, reused);
    return out;
  }
}

/// Reads all `.dart` files under [root] (skipping dot dirs, build, .dart_tool).
Map<String, String> readDartFiles(String root) {
  final Map<String, String> out = <String, String>{};
  final String base = Directory(root).absolute.path;
  for (final FileSystemEntity e in Directory(
    root,
  ).listSync(recursive: true, followLinks: false)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    final String rel = e.absolute.path
        .substring(base.length + 1)
        .replaceAll(r'\', '/');
    if (rel.split('/').any((String s) => s.startsWith('.') || s == 'build'))
      continue;
    out[rel] = e.readAsStringSync();
  }
  return out;
}

/// Polling watch loop: every [interval] re-reads files, rescans only changed
/// ones, and calls [onResult]. Cancel the returned subscription to stop.
StreamSubscription<void> watchLoop(
  String root,
  IncrementalCache cache,
  List<Finding> Function(String file, String content) scanFile,
  void Function(List<Finding> findings, int rescanned) onResult, {
  Duration interval = const Duration(seconds: 1),
}) {
  Map<String, String>? last;
  return Stream<void>.periodic(interval).listen((_) {
    final Map<String, String> now = readDartFiles(root);
    if (last != null &&
        last!.length == now.length &&
        last!.entries.every(
          (MapEntry<String, String> e) => now[e.key] == e.value,
        ))
      return;
    last = now;
    int rescanned = 0;
    final List<Finding> fs = cache.scanIncremental(
      now,
      scanFile,
      stats: (int r, int _) => rescanned = r,
    );
    cache.save();
    onResult(fs, rescanned);
  });
}
