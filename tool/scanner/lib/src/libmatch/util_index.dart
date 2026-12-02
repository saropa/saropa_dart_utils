/// Retrieval structures over the util corpus and the index loader.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../catalog/catalog.dart' show builtinCatalogTexts, defaultCatalogDir;
import '../json_access.dart';
import 'options.dart';
import 'tokens.dart';
import 'ulf_candidates.dart';
import 'unifier.dart';
import 'util_index_builder.dart';
import 'util_model.dart';
import '../state_dir.dart';

/// Keywords / literals-as-words that carry no information.
const Set<String> informativeStop = <String>{
  'return',
  'if',
  'else',
  'for',
  'while',
  'do',
  'switch',
  'case',
  'break',
  'continue',
  'in',
  'is',
  'as',
  'try',
  'catch',
  'throw',
  'null',
  'true',
  'false',
  'await',
  'async',
  'new',
  'const',
  'int',
  'double',
  'num',
  'bool',
  'String',
  'dynamic',
  'void',
  'length',
  'isEmpty',
  'isNotEmpty',
};

/// The corpus plus an inverted k-gram index of every member's anchor grams.
class UtilIndex {
  UtilIndex(this.data, {this.origin = 'memory'});

  final LibIndexData data;

  /// Where the index came from (`prebuilt:<path>`, `built:<lib>`, `cache:<path>`).
  final String origin;

  List<UtilMember> get members => data.members;

  UlfLibHashes? _ulf;

  /// ULF hashes of the util bodies: read from the artefact when present and
  /// current, else computed (and kept in [data] so a rewrite persists them).
  UlfLibHashes get ulf =>
      _ulf ??= (UlfLibHashes.fromJson(data.ulf, members.length) ?? _buildUlf());

  UlfLibHashes _buildUlf() {
    final h = UlfLibHashes.build(members);
    data.ulf = h.toJson();
    return h;
  }

  /// True when the artefact already carries usable ULF hashes.
  bool get hasStoredUlf =>
      UlfLibHashes.fromJson(data.ulf, members.length) != null;

  final Map<String, Retrieval> _byParams = <String, Retrieval>{};

  /// Templates per member index (lazily created).
  final Map<int, UnifyTemplate> _templates = <int, UnifyTemplate>{};
  final Map<int, List<String>> _l3 = <int, List<String>>{};

  UnifyTemplate templateOf(int i) =>
      _templates.putIfAbsent(i, () => UnifyTemplate.of(members[i]));

  /// Template tokens at retrieval level (holes `$H`).
  List<String> l3Of_(int i) => _l3.putIfAbsent(i, () {
        final m = members[i];
        return <String>[
          for (var k = 0; k < m.tokens.length; k++)
            m.holeOfToken[k] >= 0 ? r'$H' : l3Of(m.tokens[k]),
        ];
      });

  final Map<int, int> _info = <int, int>{};

  /// Number of informative tokens of member [i]: identifiers and member names
  /// that are neither parameters, locals nor keywords (operators and literals
  /// alone make a body too generic to trust).
  int informative(int i) => _info.putIfAbsent(i, () {
        final m = members[i];
        var n = 0;
        for (var k = 0; k < m.tokens.length; k++) {
          if (m.holeOfToken[k] >= 0) continue;
          final t = m.tokens[k];
          if (t.isEmpty ||
              localTokenRe.hasMatch(t) ||
              isLiteralText(t) ||
              m.typeParams.contains(t)) continue;
          final c = t.codeUnitAt(0);
          final ident =
              (c >= 0x61 && c <= 0x7a) || (c >= 0x41 && c <= 0x5a) || c == 0x5f;
          if (ident && !informativeStop.contains(t)) n++;
        }
        return n;
      });

  /// Retrieval tables for [o] (cached per gram size / posting cap / body size).
  Retrieval retrieval(LibMatchOptions o) {
    final key = '${o.gramK}|${o.maxPosting}|${o.minBodyTokens}';
    return _byParams.putIfAbsent(key, () => Retrieval.build(this, o));
  }

  /// Candidate lookup: gram hash -> member indexes.
  Map<int, List<int>> inverted(LibMatchOptions o) => retrieval(o).inv;

  /// Number of anchor grams of member [i] (0 = not retrievable).
  int anchors(LibMatchOptions o, int i) => retrieval(o).anchorCount[i];

  int get matchableCount => members.where((m) => m.matchable).length;

  /// Members that can never be retrieved because they are too small.
  int unretrievable(LibMatchOptions o) => List<int>.generate(
        members.length,
        (i) => i,
      ).where((i) => members[i].matchable && anchors(o, i) < 2).length;
}

class Retrieval {
  Retrieval(this.inv, this.anchorCount);

  final Map<int, List<int>> inv;
  final List<int> anchorCount;

  static Retrieval build(UtilIndex ix, LibMatchOptions o) {
    final inv = <int, List<int>>{};
    final counts = List<int>.filled(ix.members.length, 0);
    for (var i = 0; i < ix.members.length; i++) {
      final m = ix.members[i];
      if (!m.matchable || m.tokens.length < o.minBodyTokens) continue;
      final l3 = ix.l3Of_(i);
      final tp = m.typeParams.toSet();
      final skip = <bool>[for (final t in l3) t == r'$H' || tp.contains(t)];
      final grams = gramHashes(
        l3,
        o.gramK,
        skip: skip,
      ).where((g) => g >= 0).toSet();
      for (final g in grams) {
        (inv[g] ??= <int>[]).add(i);
      }
      counts[i] = grams.length;
    }
    // Drop stop-grams (too many members) and recount.
    final stop = <int>[
      for (final e in inv.entries)
        if (e.value.length > o.maxPosting) e.key,
    ];
    for (final g in stop) {
      for (final i in inv[g]!) {
        counts[i]--;
      }
      inv.remove(g);
    }
    return Retrieval(inv, counts);
  }
}

// ---------------------------------------------------------------------------
// Loading

/// Outcome of [loadLibIndex].
class LibIndexLoad {
  LibIndexLoad(this.index, this.message);
  final UtilIndex? index;

  /// Human readable source or failure explanation.
  final String message;
}

/// File name of the prebuilt index next to the catalog seeds.
const String prebuiltIndexName = 'libindex.json';

LibIndexData? _readSealedIndex(String root, String rel, List<int> secret) {
  try {
    final text = readStateText(root, rel);
    if (text == null) return null;
    final nl = text.indexOf('\n');
    if (nl < 0) return null;
    final body = text.substring(nl + 1);
    if (!verifySeal(text.substring(0, nl), <String>[body], secret: secret))
      return null;
    final d = LibIndexData.fromJson(jsonDecode(body) as Map<String, dynamic>);
    return d.version == libIndexVersion ? d : null;
  } on Object {
    return null;
  }
}

LibIndexData? _readIndexFile(String path) {
  try {
    final f = File(path);
    if (!f.existsSync()) return null;
    final d = LibIndexData.fromJson(
      jsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
    );
    return d.version == libIndexVersion ? d : null;
  } on Object {
    return null;
  }
}

/// Writes the prebuilt index for [libDir] to [outPath] (used by
/// `catalog --refresh` and `saropa_scan libmatch --build-index`).
LibIndexData writeLibIndexFile(
  String libDir,
  String outPath, {
  void Function(int, int, String)? onProgress,
}) {
  final data = LibIndexBuilder(onProgress: onProgress).build(libDir);
  data.ulf = UlfLibHashes.build(data.members).toJson();
  final f = File(outPath)..parent.createSync(recursive: true);
  f.writeAsStringSync(jsonEncode(data.toJson()));
  return data;
}

/// Directory of the installed `saropa_dart_utils` package (`lib/`), found via
/// `<root>/.dart_tool/package_config.json`; null when absent.
String? installedUtilsLib(String projectRoot) {
  try {
    final cfg = File(p.join(projectRoot, '.dart_tool', 'package_config.json'));
    if (!cfg.existsSync()) return null;
    final doc = jsonDecode(cfg.readAsStringSync()) as Map<String, dynamic>;
    for (final e in (doc['packages'] as List<dynamic>? ?? const <dynamic>[])) {
      final m = e as Map<String, dynamic>;
      if (m['name'] != 'saropa_dart_utils') continue;
      // jsonReq keeps fail-fast on a malformed package_config entry.
      final rootUri = jsonReq<String>(m, 'rootUri');
      final pkgUri = jsonOpt<String>(m, 'packageUri') ?? 'lib/';
      final base = Uri.directory(p.dirname(cfg.path));
      final root = base.resolve(rootUri);
      final lib = root.resolve(pkgUri);
      final dir = lib.toFilePath();
      return Directory(dir).existsSync() ? p.normalize(dir) : null;
    }
  } on Object {
    return null;
  }
  return null;
}

/// Finds the util index. Order: [explicitIndex] file, [libDir] (built, cached),
/// the prebuilt `assets/catalog/libindex.json`, the installed package found
/// through package_config.json (built, cached under `.saropa_scan/libindex/`).
Future<LibIndexLoad> loadLibIndex({
  String? explicitIndex,
  String? libDir,
  String? projectRoot,
  bool useCache = true,
  void Function(int, int, String)? onProgress,
}) async {
  if (explicitIndex != null) {
    final d = _readIndexFile(explicitIndex);
    return d == null
        ? LibIndexLoad(
            null,
            'index file $explicitIndex is missing, unreadable or an older format',
          )
        : LibIndexLoad(
            UtilIndex(d, origin: 'prebuilt:$explicitIndex'),
            'prebuilt index $explicitIndex',
          );
  }
  String? lib = libDir;
  if (lib == null) {
    try {
      final cat = await defaultCatalogDir();
      final pre = p.join(cat.path, prebuiltIndexName);
      final d = _readIndexFile(pre);
      if (d != null)
        return LibIndexLoad(
          UtilIndex(d, origin: 'prebuilt:$pre'),
          'prebuilt index $pre',
        );
    } on Object {
      // fall through to the embedded copy / installed package
    }
    try {
      final text = builtinCatalogTexts()[prebuiltIndexName];
      if (text != null) {
        final d = LibIndexData.fromJson(
          jsonDecode(text) as Map<String, dynamic>,
        );
        if (d.version == libIndexVersion)
          return LibIndexLoad(
            UtilIndex(d, origin: 'embedded'),
            'embedded util index',
          );
      }
    } on Object {
      // no usable embedded index
    }
    final envLib = Platform.environment['SAROPA_DART_UTILS_LIB'];
    lib = (envLib != null && envLib.isNotEmpty) ? envLib : null;
    if (lib == null && projectRoot != null)
      lib = installedUtilsLib(projectRoot);
  }
  if (lib == null || !Directory(lib).existsSync()) {
    return LibIndexLoad(
      null,
      'no util index: run `saropa_scan catalog --refresh` (writes assets/catalog/$prebuiltIndexName), '
      'pass --lib <saropa_dart_utils/lib>, or add saropa_dart_utils to the project dependencies',
    );
  }
  final hash = hashLibDir(lib);
  final cacheRel =
      'libindex/index-v$libIndexVersion-${hash.substring(0, 16)}.json';
  final secret = useCache && projectRoot != null ? userSecret() : null;
  if (secret != null) {
    // Sealed file: first line = HMAC tag (per-user secret), rest = index JSON.
    final d = _readSealedIndex(projectRoot!, cacheRel, secret);
    if (d != null && d.libHash == hash) {
      return LibIndexLoad(
        UtilIndex(
          d,
          origin: 'cache:${p.join(projectRoot, stateDirName, cacheRel)}',
        ),
        'cached index for $lib',
      );
    }
  }
  final data = LibIndexBuilder(onProgress: onProgress).build(lib);
  data.ulf = UlfLibHashes.build(data.members).toJson();
  if (secret != null) {
    final body = jsonEncode(data.toJson());
    final tag = sealBody(<String>[body], secret: secret);
    if (tag != null && ensureStateDir(projectRoot!, 'libindex') != null) {
      pruneStateFiles(projectRoot, 'libindex', (n) => n.startsWith('index-'));
      writeStateText(projectRoot, cacheRel, '$tag\n$body');
    }
  }
  return LibIndexLoad(
    UtilIndex(data, origin: 'built:$lib'),
    'built index from $lib',
  );
}
