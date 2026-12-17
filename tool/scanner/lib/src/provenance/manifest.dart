/// Tool provenance manifest: `.saropa/scan/provenance/<stepId>.json`.
///
/// Records what the TOOL did (file/edit hashes, rule, assurance, catalog and
/// tool versions). The digest (SHA-256 of the canonical JSON without the
/// `digest` field) goes into the commit trailer `Saropa-Scan-Manifest:`. See
/// WIRING.md for what this does and does not prove.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../catalog/catalog.dart' show CatalogEntry;
import '../fix/fix_types.dart';
import '../fix/journal.dart' show atomicWrite, safeProjectPath;
import '../fix/text_utils.dart';
import 'comments.dart' show kProvenanceEditKey;
import 'hashing.dart';
import '../state_dir.dart' show migrateLegacyState, stateDirName;
import '../json_access.dart'; // jsonReq/jsonOpt: lint-clean JSON reads

const int kManifestSchema = 1;

/// Versions that identify the tool state of a run.
class ToolContext {
  const ToolContext({
    required this.toolVersion,
    required this.catalogHash,
    this.catalogVersion = 1,
  });
  final String toolVersion;

  /// `sha256:...` over the catalog files (see [catalogDigest]).
  final String catalogHash;
  final int catalogVersion;
}

/// Hash over every `*.json` file of a catalog directory (sorted by name).
String catalogDigest(Directory dir) {
  final List<File> files = dir.existsSync()
      ? (dir
          .listSync()
          .whereType<File>()
          .where((File f) => f.path.endsWith('.json'))
          .toList()
        ..sort(
          (File a, File b) => p.basename(a.path).compareTo(p.basename(b.path)),
        ))
      : <File>[];
  final StringBuffer b = StringBuffer();
  for (final File f in files) {
    b
      ..write(p.basename(f.path))
      ..write(':')
      ..write(sha256Hex(f.readAsBytesSync()))
      ..write('\n');
  }
  return 'sha256:${sha256OfString(b.toString())}';
}

/// Order-independent `sha256:...` digest of the catalog entries actually
/// loaded (works for the embedded catalog, where no directory exists).
String catalogDigestOfEntries(Iterable<CatalogEntry> entries) {
  final List<String> lines =
      entries.map((CatalogEntry e) => jsonEncode(e.toJson())).toList()..sort();
  return 'sha256:${sha256OfString(lines.join('\n'))}';
}

/// Assurance label of a finding: `fix.assurance`, else `fix.safety`.
String assuranceOf(Map<String, dynamic> finding) {
  final Object? fix = finding['fix'];
  if (fix is Map) {
    final Object? a = fix['assurance'];
    if (a is String && a.isNotEmpty) return a;
    final Object? s = fix['safety'];
    if (s is String && s.isNotEmpty) return s;
  }
  return 'unknown';
}

/// Findings whose fix FixRunner applied: those that carry a fix, pass the
/// [rules]/[maxSafety] filters and are not in `result.skipped`.
List<Map<String, dynamic>> appliedFindings(
  List<Map<String, dynamic>> findings,
  FixResult result, {
  String maxSafety = 'safe',
  Set<String>? rules,
}) {
  final Set<String> skippedKeys = result.skipped
      .map((SkippedFix s) => '${s.ruleId}\u0000${s.file}\u0000${s.range}')
      .toSet();
  final List<Map<String, dynamic>> out = <Map<String, dynamic>>[];
  for (int i = 0; i < findings.length; i++) {
    final FixFinding? f = FixFinding.tryParse(i, findings[i]);
    if (f == null) continue;
    if (rules != null && !rules.contains(f.ruleId)) continue;
    if (safetyRank(f.safety) > safetyRank(maxSafety)) continue;
    if (skippedKeys.contains('${f.ruleId}\u0000${f.file}\u0000${f.range}'))
      continue;
    out.add(findings[i]);
  }
  return out;
}

/// Builds the manifest map (without `digest`; use [sealManifest]).
///
/// [before]/[after]: root-relative path -> file bytes before/after the run.
/// [afterBlobs]: optional git blob ids of the after-state (what git will store
/// after clean filters such as autocrlf); used by verification.
Map<String, dynamic> buildManifest({
  required String runId,
  required String sessionId,
  required List<Map<String, dynamic>> applied,
  required Map<String, List<int>> before,
  required Map<String, List<int>> after,
  required ToolContext context,
  Map<String, String> afterBlobs = const <String, String>{},
  DateTime? now,
  String? stepKey,
}) {
  final Map<String, String> eols = <String, String>{};
  final Map<String, String> beforeText = <String, String>{};
  before.forEach((String path, List<int> bytes) {
    final SourceFile? sf = SourceFile.decode(bytes);
    if (sf != null) {
      beforeText[path] = sf.text;
      eols[path] = sf.eol;
    }
  });
  final List<Map<String, dynamic>> edits = <Map<String, dynamic>>[];
  final Set<String> assurances = <String>{};
  final Set<String> rules = <String>{};
  for (final Map<String, dynamic> fnd in applied) {
    final FixFinding? f = FixFinding.tryParse(0, fnd);
    if (f == null) continue;
    final String assurance = assuranceOf(fnd);
    assurances.add(assurance);
    rules.add(f.ruleId);
    final Object? rawEdits = (jsonReq<Map>(fnd, 'fix'))['edits'];
    for (final Object? re in rawEdits as List<dynamic>) {
      if (re is! Map || re[kProvenanceEditKey] != null) continue;
      final String file = '${re['file'] ?? f.file}'.replaceAll(r'\', '/');
      final String? text = beforeText[file];
      if (text == null) continue;
      final FixEdit e = FixEdit.fromJson(<String, dynamic>{
        ...re.cast<String, dynamic>(),
        'file': file,
      });
      final List<int> st = lineStarts(text);
      final int? s = toOffset(text, st, e.range.startLine, e.range.startCol);
      final int? en = toOffset(text, st, e.range.endLine, e.range.endCol);
      if (s == null || en == null || en < s) continue;
      edits.add(<String, dynamic>{
        'file': file,
        'ruleId': f.ruleId,
        'range': <String, int>{
          'startLine': e.range.startLine,
          'startCol': e.range.startCol,
          'endLine': e.range.endLine,
          'endCol': e.range.endCol,
        },
        'assurance': assurance,
        'beforeHash': 'sha256:${sha256OfString(text.substring(s, en))}',
        'afterHash':
            'sha256:${sha256OfString(normalizeEol(e.newText, eols[file]!))}',
      });
    }
  }
  edits.sort((Map<String, dynamic> a, Map<String, dynamic> b) {
    final int c = '${a['file']}'.compareTo('${b['file']}');
    if (c != 0) return c;
    final Map<String, int> ra = jsonReq<Map<String, int>>(a, 'range'),
        rb = jsonReq<Map<String, int>>(b, 'range');
    final int l = ra['startLine']!.compareTo(rb['startLine']!);
    return l != 0 ? l : ra['startCol']!.compareTo(rb['startCol']!);
  });
  final List<String> paths =
      after.keys.map((String k) => k.replaceAll(r'\', '/')).toList()..sort();
  final List<Map<String, dynamic>> files = <Map<String, dynamic>>[
    for (final String path in paths)
      <String, dynamic>{
        'path': path,
        'beforeHash':
            before[path] == null ? null : 'sha256:${sha256Hex(before[path]!)}',
        'afterHash': 'sha256:${sha256Hex(after[path]!)}',
        if (afterBlobs[path] != null) 'afterBlob': afterBlobs[path],
      },
  ];
  return <String, dynamic>{
    'schema': kManifestSchema,
    'runId': runId,
    'session': sessionId,
    if (stepKey != null) 'step': stepKey,
    'createdAt': (now ?? DateTime.now()).toUtc().toIso8601String(),
    'tool': <String, dynamic>{
      'name': 'saropa_scan',
      'version': context.toolVersion,
    },
    'catalog': <String, dynamic>{
      'hash': context.catalogHash,
      'version': context.catalogVersion,
    },
    'rules': (rules.toList()..sort()),
    'assurance': (assurances.toList()..sort()),
    'files': files,
    'edits': edits,
  };
}

/// Computes the digest and returns the manifest with a `digest` field.
Map<String, dynamic> sealManifest(Map<String, dynamic> m) {
  final Map<String, dynamic> body = Map<String, dynamic>.of(m)
    ..remove('digest');
  return <String, dynamic>{...body, 'digest': digestOf(body)};
}

/// Digest the manifest SHOULD have (ignores the stored `digest` field).
String computeManifestDigest(Map<String, dynamic> m) =>
    digestOf(Map<String, dynamic>.of(m)..remove('digest'));

/// Root-relative path of a manifest.
String manifestRelPath(String stepId) =>
    '$stateDirName/provenance/$stepId.json';

/// Writes the sealed manifest; returns its root-relative path.
String writeManifest(String root, Map<String, dynamic> sealed) {
  final String rel = manifestRelPath('${sealed['runId']}');
  // `.saropa/scan` lives in the untrusted repo: refuse symlinked components
  // (UnsafePathException) before creating directories or writing.
  safeProjectPath(root, rel);
  Directory(p.dirname(p.join(root, rel))).createSync(recursive: true);
  atomicWrite(
    rel,
    utf8.encode('${const JsonEncoder.withIndent('  ').convert(sealed)}\n'),
    root: root,
  );
  return rel;
}

/// Reads the before/after bytes of a FixRunner run from its undo journal
/// (`.saropa/scan/undo/<fixRunId>`) and the current files.
({Map<String, List<int>> before, Map<String, List<int>> after}) readRunBytes(
  String root,
  String fixRunId,
) {
  migrateLegacyState(root); // journal may still sit in the legacy dir
  final Directory dir = Directory(
    p.join(root, stateDirName, 'undo', fixRunId),
  );
  final Map<String, dynamic> m = jsonDecode(
    File(p.join(dir.path, 'manifest.json')).readAsStringSync(),
  ) as Map<String, dynamic>;
  final Map<String, List<int>> before = <String, List<int>>{};
  final Map<String, List<int>> after = <String, List<int>>{};
  for (final Object? e in jsonReq<List<dynamic>>(m, 'files')) {
    final Map<String, dynamic> f = e as Map<String, dynamic>;
    final String path = jsonReq<String>(f, 'path');
    before[path] =
        File(p.join(dir.path, jsonReq<String>(f, 'backup'))).readAsBytesSync();
    after[path] = File(p.join(root, path)).readAsBytesSync();
  }
  return (before: before, after: after);
}
