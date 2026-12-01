/// Content-hash incremental cache for per-file scan findings.
///
/// Stored in `.saropa_scan/cache/scan-v<N>-<key>.json` where `<key>` hashes
/// the tool version, the catalog and the findings-relevant configuration. A
/// different catalog or config therefore selects a different file; stale
/// cache files are pruned on save. Entries are keyed by relative path and
/// verified by the SHA-1 of the file content.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'catalog/catalog.dart';
import 'config.dart';
import 'report/report.dart' show toolVersion;

const int cacheFormatVersion = 1;
/// Same constant as `--version` (single source: `toolVersion` in report.dart,
/// checked against pubspec.yaml by test/bugsweep/version_test.dart).
const String scannerVersion = toolVersion;

/// SHA-1 hex of file [bytes].
String contentHash(List<int> bytes) => sha1.convert(bytes).toString();

/// Hash of the catalog entries (order independent).
String catalogHash(Iterable<CatalogEntry> catalog) {
  final lines = catalog.map((e) => jsonEncode(e.toJson())).toList()..sort();
  return sha1.convert(utf8.encode(lines.join('\n'))).toString();
}

/// Hash of the configuration that changes per-file findings.
String configHash(ScanConfig cfg, double minConfidence) {
  final sev = cfg.severities.keys.toList()..sort();
  final doc = <String, dynamic>{
    'sev': <String>[for (final k in sev) '$k=${cfg.severities[k]}'],
    'ignore': cfg.ignoreRules.toList()..sort(),
    'minConf': minConfidence,
  };
  return sha1.convert(utf8.encode(jsonEncode(doc))).toString();
}

/// One cached file.
class CacheEntry {
  CacheEntry(this.hash, this.findings);
  final String hash;

  /// Findings as JSON maps (raw matcher output, before low-priority scaling).
  final List<Map<String, dynamic>> findings;
}

/// Per-file findings cache.
class ScanCache {
  ScanCache._(this.dir, this.key, this._entries);

  /// Opens (or creates in memory) the cache for [root]. [key] combines catalog + config + version.
  factory ScanCache.open(String root, {required String catalogKey, required String configKey}) {
    final key = sha1.convert(utf8.encode('$scannerVersion|$cacheFormatVersion|$catalogKey|$configKey')).toString().substring(0, 16);
    final dir = p.join(root, '.saropa_scan', 'cache');
    final entries = <String, CacheEntry>{};
    final f = File(p.join(dir, _fileName(key)));
    try {
      if (f.existsSync()) {
        final j = jsonDecode(f.readAsStringSync());
        if (j is Map && j['v'] == cacheFormatVersion && j['key'] == key) {
          final files = j['files'];
          if (files is Map) {
            files.forEach((k, v) {
              if (v is Map && v['h'] is String && v['f'] is List) {
                entries['$k'] = CacheEntry(
                  v['h'] as String,
                  (v['f'] as List<dynamic>).map((e) => (e as Map).cast<String, dynamic>()).toList(),
                );
              }
            });
          }
        }
      }
    } on Object {
      entries.clear(); // corrupt cache: start fresh
    }
    return ScanCache._(dir, key, entries);
  }

  static String _fileName(String key) => 'scan-v$cacheFormatVersion-$key.json';

  final String dir;
  final String key;
  final Map<String, CacheEntry> _entries;
  bool _dirty = false;

  int get length => _entries.length;

  CacheEntry? lookup(String rel) => _entries[rel];

  /// Cached hash for [rel] (to be compared by whoever reads the file).
  String? hashOf(String rel) => _entries[rel]?.hash;

  void store(String rel, String hash, List<Map<String, dynamic>> findings) {
    _entries[rel] = CacheEntry(hash, findings);
    _dirty = true;
  }

  /// Writes the cache atomically; drops entries whose file vanished and stale cache files.
  /// Never throws.
  void save(String root) {
    try {
      final d = Directory(dir)..createSync(recursive: true);
      var changed = _dirty;
      _entries.removeWhere((rel, _) {
        final gone = !File(p.join(root, rel)).existsSync();
        if (gone) changed = true;
        return gone;
      });
      final target = File(p.join(dir, _fileName(key)));
      if (changed || !target.existsSync()) {
        final rels = _entries.keys.toList()..sort();
        final doc = <String, dynamic>{
          'v': cacheFormatVersion,
          'key': key,
          'files': <String, dynamic>{
            for (final r in rels) r: <String, dynamic>{'h': _entries[r]!.hash, 'f': _entries[r]!.findings},
          },
        };
        final tmp = File('${target.path}.tmp$pid');
        tmp.writeAsStringSync(jsonEncode(doc));
        tmp.renameSync(target.path);
      }
      for (final e in d.listSync()) {
        final n = p.basename(e.path);
        if (e is File && n.startsWith('scan-v') && n != _fileName(key)) {
          try {
            e.deleteSync();
          } on FileSystemException {
            // ignore
          }
        }
      }
      _dirty = false;
    } on Object {
      // Cache is best-effort.
    }
  }
}
