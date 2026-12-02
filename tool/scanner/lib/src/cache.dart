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
import 'json_access.dart';
import 'report/report.dart' show toolVersion;
import 'state_dir.dart';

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
///
/// Every entry carries the source file's content hash (`h`), a SHA-256 of its
/// findings body (`b`) and an HMAC seal (`s`) keyed by a per-user secret that
/// lives outside the repository ([sealBody]). An entry that fails any check is
/// ignored, so a cache committed to a hostile repo cannot inject findings or
/// fix edits. All reads and writes go through `state_dir.dart` (no symlinks).
class ScanCache {
  ScanCache._(this.dir, this.key, this._entries, this._secret);

  /// Opens (or creates in memory) the cache for [root]. [key] combines catalog + config + version.
  factory ScanCache.open(
    String root, {
    required String catalogKey,
    required String configKey,
  }) {
    final key = sha1
        .convert(
          utf8.encode(
            '$scannerVersion|$cacheFormatVersion|$catalogKey|$configKey',
          ),
        )
        .toString()
        .substring(0, 16);
    final dir = p.join(root, stateDirName, 'cache');
    final entries = <String, CacheEntry>{};
    final secret = userSecret();
    if (secret != null) {
      try {
        final text = readStateText(root, p.join('cache', _fileName(key)));
        if (text != null) {
          final j = jsonDecode(text);
          if (j is Map &&
              jsonOpt<Object>(j, 'v') == cacheFormatVersion &&
              jsonOpt<Object>(j, 'key') == key) {
            final files = jsonOpt<Object>(j, 'files');
            if (files is Map) {
              files.forEach((k, v) {
                if (v is! Map) return;
                // jsonOpt: any missing / wrong-typed field rejects the entry
                // (same outcome as the former `is!` checks).
                final h = jsonOpt<String>(v, 'h');
                final f = jsonOpt<List<dynamic>>(v, 'f');
                final b = jsonOpt<String>(v, 'b');
                if (h == null || f == null || b == null) return;
                final body = jsonEncode(f);
                if (sha256Hex(body) != b) return;
                if (!verifySeal(
                    jsonOpt<String>(v, 's'),
                    <String>[
                      key,
                      '$k',
                      h,
                      b,
                    ],
                    secret: secret)) return;
                entries['$k'] = CacheEntry(
                  h,
                  f.map((e) => (e as Map).cast<String, dynamic>()).toList(),
                );
              });
            }
          }
        }
      } on Object {
        entries.clear(); // corrupt cache: start fresh
      }
    }
    return ScanCache._(dir, key, entries, secret);
  }

  static String _fileName(String key) => 'scan-v$cacheFormatVersion-$key.json';

  final String dir;
  final String key;
  final Map<String, CacheEntry> _entries;
  final List<int>? _secret;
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
  /// Never throws; writes nothing when the state dir is unsafe or no user secret exists.
  void save(String root) {
    final secret = _secret;
    if (secret == null) return;
    try {
      if (ensureStateDir(root, 'cache') == null) return;
      var changed = _dirty;
      _entries.removeWhere((rel, _) {
        final gone = !File(p.join(root, rel)).existsSync();
        if (gone) changed = true;
        return gone;
      });
      final rel = p.join('cache', _fileName(key));
      if (changed || !stateFileExists(root, rel)) {
        final rels = _entries.keys.toList()..sort();
        final files = <String, dynamic>{};
        for (final r in rels) {
          final e = _entries[r]!;
          final b = sha256Hex(jsonEncode(e.findings));
          files[r] = <String, dynamic>{
            'h': e.hash,
            'f': e.findings,
            'b': b,
            's': sealBody(<String>[key, r, e.hash, b], secret: secret),
          };
        }
        writeStateText(
          root,
          rel,
          jsonEncode(<String, dynamic>{
            'v': cacheFormatVersion,
            'key': key,
            'files': files,
          }),
        );
      }
      final mine = _fileName(key);
      pruneStateFiles(
        root,
        'cache',
        (n) => n.startsWith('scan-v') && n != mine,
      );
      _dirty = false;
    } on Object {
      // Cache is best-effort.
    }
  }
}
