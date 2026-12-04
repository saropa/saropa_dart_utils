/// Util catalog: entries, loader and generator.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:crypto/crypto.dart' show sha1;
import 'package:path/path.dart' as p;

import 'builtin_catalog.g.dart';
import '../json_access.dart';
import '../package_private.dart';

/// One catalog entry (contract: plans/scanner/ARCHITECTURE.md).
class CatalogEntry {
  const CatalogEntry({
    required this.id,
    required this.util,
    required this.import,
    this.pattern = '',
    this.replacement,
    this.receiverType = '',
    this.confidence = 0.5,
    this.safety = 'review',
    this.notes = '',
    this.matcher = 'reference',
    this.message = '',
    this.guards = const <String, dynamic>{},
    this.needsResolve = false,
    this.resolvedConfidence,
    this.why = '',
  });

  factory CatalogEntry.fromJson(Map<String, dynamic> j) => CatalogEntry(
        // WHY: typed reader (json_access) instead of a raw literal-key cast; wrong/missing key -> FormatException, not TypeError.
        id: jsonReq<String>(j, 'id'),
        util: (j['util'] as String?) ?? '',
        import: (j['import'] as String?) ?? '',
        pattern: (j['pattern'] as String?) ?? '',
        replacement: j['replacement'] as String?,
        receiverType: (j['receiverType'] as String?) ?? '',
        confidence: ((j['confidence'] as num?) ?? 0.5).toDouble(),
        safety: (j['safety'] as String?) ?? 'review',
        notes: (j['notes'] as String?) ?? '',
        matcher: (j['matcher'] as String?) ?? 'reference',
        message: (j['message'] as String?) ?? '',
        guards:
            (j['guards'] as Map<String, dynamic>?) ?? const <String, dynamic>{},
        needsResolve: (j['needsResolve'] as bool?) ?? false,
        resolvedConfidence: (j['resolvedConfidence'] as num?)?.toDouble(),
        // Trimmed so stray whitespace in hand-written seeds never leaks into
        // the composed finding message ("... Why: <why> Replace with ...").
        why: ((j['why'] as String?) ?? '').trim(),
      );

  final String id;
  final String util;
  final String import;

  /// Dart source template with `$1..$9` operand holes and `$A..$F` argument
  /// holes (matcher `tokens`) or a Dart RegExp source (matcher `regex`).
  final String pattern;
  final String? replacement;
  final String receiverType;
  final double confidence;

  /// `safe`, `review` or `unsafe`.
  final String safety;
  final String notes;

  /// `tokens`, `regex`, or `reference` (documentation only, never matched).
  final String matcher;
  final String message;

  /// Optional matcher guards (see `match/guards.dart`); empty = none.
  final Map<String, dynamic> guards;

  /// The pattern fits several receiver types: verify with the resolved-type layer by default.
  final bool needsResolve;

  /// Confidence once the receiver type is CONFIRMED by the resolved-type layer (null = confidence + 0.05).
  final double? resolvedConfidence;

  /// Reason the replacement is worth making (a concrete benefit or the bug it
  /// avoids), shown in every finding as `Why: <why>`. Written once per rule id
  /// in the seed files and copied to the id's other entries by [inheritWhy];
  /// empty only for rules that have not been given one yet.
  final String why;

  /// Copy of this entry with [why] set; used by [inheritWhy] so the shared
  /// reason reaches entries that do not repeat it.
  CatalogEntry withWhy(String why) => CatalogEntry(
        id: id,
        util: util,
        import: import,
        pattern: pattern,
        replacement: replacement,
        receiverType: receiverType,
        confidence: confidence,
        safety: safety,
        notes: notes,
        matcher: matcher,
        message: message,
        guards: guards,
        needsResolve: needsResolve,
        resolvedConfidence: resolvedConfidence,
        why: why,
      );

  /// True for rules the default type check applies to (`needsResolve`, or notes flagging the type ambiguity).
  bool get isTypeAmbiguous => needsResolve || notes.contains('Type-ambiguous');

  bool get isMatchable =>
      (matcher == 'tokens' || matcher == 'regex') && pattern.isNotEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'util': util,
        'import': import,
        'pattern': pattern,
        if (replacement != null) 'replacement': replacement,
        'receiverType': receiverType,
        'confidence': confidence,
        'safety': safety,
        'notes': notes,
        'matcher': matcher,
        'message': message,
        if (guards.isNotEmpty) 'guards': guards,
        if (needsResolve) 'needsResolve': true,
        if (resolvedConfidence != null)
          'resolvedConfidence': resolvedConfidence,
        // Emitted so worker isolates (which rebuild entries from toJson) and
        // the scan cache hash both see the reason; a changed reason must
        // invalidate cached finding messages.
        if (why.isNotEmpty) 'why': why,
      };
}

/// Copies each rule id's `why` onto every entry of that id that lacks one.
///
/// The reason is written once per id (single source of truth) but an id often
/// has several pattern entries, possibly across files; without this step only
/// the one carrying the text would explain itself. When entries of one id
/// disagree, the last one in [entries] wins, so a later file or a config
/// overlay can restate the reason. Entries that already carry a `why` keep it.
List<CatalogEntry> inheritWhy(List<CatalogEntry> entries) {
  final byId = <String, String>{
    for (final e in entries)
      if (e.why.isNotEmpty) e.id: e.why,
  };
  return <CatalogEntry>[for (final e in entries) _fillWhy(e, byId[e.id])];
}

/// [e] with [shared] as its reason when it has none; an explicit reason on an
/// entry is never overwritten.
CatalogEntry _fillWhy(CatalogEntry e, String? shared) =>
    e.why.isEmpty && shared != null ? e.withWhy(shared) : e;

/// Directory named by `SAROPA_SCAN_CATALOG`, or null when unset/empty.
Directory? explicitCatalogDir() {
  final env = Platform.environment['SAROPA_SCAN_CATALOG'];
  return env != null && env.isNotEmpty ? Directory(env) : null;
}

/// `assets/catalog` next to this package on disk (dev checkout, `dart run`,
/// global activate). In an AOT exe this is a guess relative to the exe and
/// usually does not exist: callers fall back to the embedded catalog.
Future<Directory> diskCatalogDir() async {
  try {
    final uri = await Isolate.resolvePackageUri(
      Uri.parse('package:saropa_scan/saropa_scan.dart'),
    );
    if (uri != null) {
      final lib = p.dirname(uri.toFilePath());
      return Directory(p.normalize(p.join(lib, '..', 'assets', 'catalog')));
    }
  } on Object {
    // fall through to the script-relative guess
  }
  return Directory(
    p.normalize(
      p.join(
        p.dirname(Platform.script.toFilePath()),
        '..',
        'assets',
        'catalog',
      ),
    ),
  );
}

/// Locates `assets/catalog` of this package (`SAROPA_SCAN_CATALOG` wins).
Future<Directory> defaultCatalogDir() async =>
    explicitCatalogDir() ?? await diskCatalogDir();

final RegExp _fixImportRe = RegExp(
  r'^package:saropa_dart_utils/[A-Za-z0-9_./-]+\.dart$',
);

/// True when [uri] may be written into user source by `fix`: only
/// `package:saropa_dart_utils/<path>.dart` with characters in `[A-Za-z0-9_./-]`
/// (no quotes, newlines, `..`, other packages or `dart:` libraries).
bool isAllowedFixImportUri(String uri) =>
    uri.length <= 200 &&
    _fixImportRe.hasMatch(uri) &&
    !uri.contains('..') &&
    !uri.contains('//');

/// Loads every `*.json` in [dir] (`{ "entries": [...] }` or a bare list).
/// Entries in later files (sorted by name) with the same id+pattern replace
/// earlier ones.
List<CatalogEntry> loadCatalog(Directory dir, {List<String>? warnings}) {
  if (!dir.existsSync()) return <CatalogEntry>[];
  final files = dir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.json'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  return loadCatalogTexts(
    files.map((f) => f.readAsStringSync()),
    warnings: warnings,
  );
}

/// Same merge rules as [loadCatalog] over already-read JSON documents.
///
/// Rules whose `import` is not an allowed fix import (see [isAllowedFixImportUri])
/// are rejected here, with a line added to [warnings].
List<CatalogEntry> loadCatalogTexts(
  Iterable<String> texts, {
  List<String>? warnings,
}) {
  final byKey = <String, CatalogEntry>{};
  for (final text in texts) {
    final decoded = jsonDecode(text);
    if (decoded is Map && decoded['entries'] is! List)
      continue; // e.g. verification.json
    final list = decoded is Map
        ? jsonReq<List<dynamic>>(decoded, 'entries')
        : decoded as List<dynamic>;
    for (final e in list) {
      final entry = CatalogEntry.fromJson(e as Map<String, dynamic>);
      if (entry.import.isNotEmpty && !isAllowedFixImportUri(entry.import)) {
        warnings?.add(
          'Rejected catalog rule ${entry.id}: import is not an allowed '
          'package:saropa_dart_utils/ URI (${jsonEncode(entry.import)}).',
        );
        continue;
      }
      byKey['${entry.id}|${entry.matcher}|${entry.pattern}'] = entry;
    }
  }
  // Inherit after every file is merged: the reason may sit in a different
  // file from the pattern entries that need it.
  return inheritWhy(byKey.values.toList());
}

/// The catalog compiled into the executable (see `tool/gen_embed.dart`):
/// file name -> JSON text, sorted by name.
Map<String, String> builtinCatalogTexts() => <String, String>{
      for (final e in kBuiltinCatalogGzB64.entries)
        e.key: utf8.decode(gzip.decode(base64.decode(e.value))),
    };

/// Entries of the embedded catalog (never touches the disk).
List<CatalogEntry> loadBuiltinCatalog() =>
    loadCatalogTexts(builtinCatalogTexts().values);

/// Short stable identifier of a catalog's matching content.
String catalogVersion(List<CatalogEntry> entries) {
  final keys = <String>[
    for (final e in entries)
      '${e.id}|${e.matcher}|${e.pattern}|${e.replacement}|${e.safety}|${e.confidence}',
  ]..sort();
  final h =
      sha1.convert(utf8.encode(keys.join('\n'))).toString().substring(0, 8);
  return '${entries.where((e) => e.isMatchable).length} rules #$h';
}

/// Result of [resolveCatalog].
class LoadedCatalog {
  LoadedCatalog(
    this.entries,
    this.origin,
    this.version, {
    this.verification,
    this.warnings = const <String>[],
  });

  final List<CatalogEntry> entries;

  /// Human-readable source: a directory path or `built-in`.
  final String origin;
  final String version;

  /// Result of applying `verification.json`; null when there was no report.
  final Map<String, dynamic>? verification;
  final List<String> warnings;

  bool get isEmpty => entries.where((e) => e.isMatchable).isEmpty;
}

/// Resolves the catalog. Order: [override] (`--catalog-dir`) >
/// `SAROPA_SCAN_CATALOG` > package directory on disk > built-in (embedded).
/// An explicitly named directory is never silently replaced by the built-in
/// one. [overlayDirs] (config `catalog:`) layer on top of the base.
/// [applyReport] receives the base entries plus the decoded
/// `verification.json` (when present) and returns the adjusted entries.
Future<LoadedCatalog> resolveCatalog({
  String? override,
  List<Directory> overlayDirs = const <Directory>[],
  List<CatalogEntry> Function(List<CatalogEntry>, Map<String, dynamic>)?
      applyReport,
}) async {
  final warnings = <String>[];
  var origin = 'built-in';
  var base = <CatalogEntry>[];
  Map<String, dynamic>? report;
  Map<String, dynamic>? readReport(String text) {
    try {
      final j = jsonDecode(text);
      return j is Map<String, dynamic> && j['rules'] is Map ? j : null;
    } on Object {
      return null;
    }
  }

  Directory? dir =
      override != null ? Directory(override) : explicitCatalogDir();
  final explicit = dir != null;
  dir ??= await diskCatalogDir();
  if (dir.existsSync()) {
    base = loadCatalog(dir, warnings: warnings);
    origin = dir.path;
    final f = File(p.join(dir.path, 'verification.json'));
    if (f.existsSync()) report = readReport(f.readAsStringSync());
  }
  if (base.where((e) => e.isMatchable).isEmpty && !explicit) {
    base = loadBuiltinCatalog();
    origin = 'built-in';
    final v = builtinCatalogTexts()['verification.json'];
    report = v == null ? null : readReport(v);
  } else if (explicit && !dir.existsSync()) {
    origin = dir.path;
    warnings.add('Catalog directory not found: ${dir.path}');
  }
  if (report != null && applyReport != null) base = applyReport(base, report);
  final byKey = <String, CatalogEntry>{
    for (final e in base) '${e.id}|${e.matcher}|${e.pattern}': e,
  };
  for (final d in overlayDirs) {
    for (final e in loadCatalog(d, warnings: warnings)) {
      byKey['${e.id}|${e.matcher}|${e.pattern}'] = e;
    }
  }
  // Re-run inheritance over base + overlays: an overlay pattern for an existing
  // id gets the base reason, and the verification copies keep theirs.
  final all = inheritWhy(byKey.values.toList());
  return LoadedCatalog(
    all,
    origin,
    catalogVersion(all),
    verification: report,
    warnings: warnings,
  );
}

/// Derives reference entries from public extension members and top-level
/// functions under `<libDir>`. Output is deterministic (sorted by id).
List<CatalogEntry> generateCatalog(Directory libDir) {
  final out = <CatalogEntry>[];
  final root = libDir.parent.path;
  final pkgName = _pkgName(root);
  final files = libDir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final f in files) {
    final rel = p.posix.joinAll(p.split(p.relative(f.path, from: libDir.path)));
    // A catalog entry carries an import URI, which must never point into lib/src.
    if (isPackagePrivate(rel)) continue;
    final parts = p.posix.split(rel);
    final area =
        parts.length > 1 ? parts.first : p.posix.basenameWithoutExtension(rel);
    final result = parseString(
      content: f.readAsStringSync(),
      throwIfDiagnostics: false,
    );
    final v = _MemberVisitor();
    result.unit.accept(v);
    final imp = 'package:$pkgName/$rel';
    for (final m in v.members) {
      out.add(
        CatalogEntry(
          id: '$area.${m.member}',
          util: m.owner.isEmpty ? m.member : '${m.owner}.${m.member}',
          import: imp,
          receiverType: m.receiver,
          confidence: 0.0,
          safety: 'review',
          notes: m.signature,
          matcher: 'reference',
          message: m.doc,
        ),
      );
    }
  }
  out.sort(
    (a, b) => a.id.compareTo(b.id) != 0
        ? a.id.compareTo(b.id)
        : a.util.compareTo(b.util),
  );
  return out;
}

String _pkgName(String root) {
  final pub = File(p.join(root, 'pubspec.yaml'));
  if (pub.existsSync()) {
    final m = RegExp(
      r'^name:\s*(\S+)',
      multiLine: true,
    ).firstMatch(pub.readAsStringSync());
    if (m != null) return m.group(1)!;
  }
  return p.basename(root);
}

/// Writes [entries] to `<dir>/generated.json`.
///
/// `catalog --refresh` regenerates this file from source, which knows nothing
/// of hand-written reasons: any `why` already in the old file is carried over
/// by id so a refresh never silently deletes one.
void writeGenerated(
  Directory dir,
  List<CatalogEntry> entries, {
  String? utilVersion,
}) {
  dir.createSync(recursive: true);
  final kept =
      _keepExistingWhys(File(p.join(dir.path, 'generated.json')), entries);
  const enc = JsonEncoder.withIndent('  ');
  File(p.join(dir.path, 'generated.json')).writeAsStringSync(
    '${enc.convert(<String, dynamic>{
          'version': 1,
          if (utilVersion != null) 'utilVersion': utilVersion,
          'source':
              'generated from lib/ public extension members and top-level functions',
          'entries': kept.map((e) => e.toJson()).toList()
        })}\n',
  );
}

/// [entries] with the `why` of same-id entries in the existing [file] filled
/// in; unchanged when the file is missing or unreadable.
List<CatalogEntry> _keepExistingWhys(File file, List<CatalogEntry> entries) {
  if (!file.existsSync()) return entries;
  try {
    final old = loadCatalogTexts(<String>[file.readAsStringSync()]);
    final byId = <String, String>{
      for (final e in old)
        if (e.why.isNotEmpty) e.id: e.why,
    };
    return <CatalogEntry>[for (final e in entries) _fillWhy(e, byId[e.id])];
  } on Object {
    // A corrupt old file must not block a refresh: it is being replaced anyway.
    return entries;
  }
}

class _Member {
  _Member(this.owner, this.member, this.receiver, this.signature, this.doc);
  final String owner;
  final String member;
  final String receiver;
  final String signature;
  final String doc;
}

class _MemberVisitor extends RecursiveAstVisitor<void> {
  final List<_Member> members = <_Member>[];

  @override
  void visitExtensionDeclaration(ExtensionDeclaration node) {
    final name = node.name?.lexeme;
    if (name == null || name.startsWith('_')) return;
    final on = node.onClause?.extendedType.toSource() ?? '';
    for (final m in node.members) {
      if (m is MethodDeclaration) {
        final n = m.name.lexeme;
        if (n.startsWith('_') || m.isOperator) continue;
        members.add(_Member(name, n, on, _sig(m), _doc(m)));
      }
    }
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (node.parent is! CompilationUnit) return;
    final n = node.name.lexeme;
    if (n.startsWith('_')) return;
    final ret = node.returnType?.toSource() ?? 'dynamic';
    final params = node.functionExpression.parameters?.toSource() ?? '';
    final kind = node.isGetter ? 'get ' : '';
    members.add(_Member('', n, '', '$ret $kind$n$params', _doc(node)));
  }

  static String _sig(MethodDeclaration m) {
    final ret = m.returnType?.toSource() ?? 'dynamic';
    final kind = m.isGetter ? 'get ' : (m.isSetter ? 'set ' : '');
    final params = m.isGetter ? '' : (m.parameters?.toSource() ?? '');
    final st = m.isStatic ? 'static ' : '';
    return '$st$ret $kind${m.name.lexeme}$params';
  }

  static String _doc(AnnotatedNode n) {
    final c = n.documentationComment;
    if (c == null) return '';
    for (final t in c.tokens) {
      final line = t.lexeme.replaceFirst(RegExp(r'^///\s?'), '').trim();
      if (line.isNotEmpty) return line;
    }
    return '';
  }
}
