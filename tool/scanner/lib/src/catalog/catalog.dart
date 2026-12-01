/// Util catalog: entries, loader and generator.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:path/path.dart' as p;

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
  });

  factory CatalogEntry.fromJson(Map<String, dynamic> j) => CatalogEntry(
        id: j['id'] as String,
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
        guards: (j['guards'] as Map<String, dynamic>?) ?? const <String, dynamic>{},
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

  bool get isMatchable => (matcher == 'tokens' || matcher == 'regex') && pattern.isNotEmpty;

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
      };
}

/// Locates `assets/catalog` of this package.
Future<Directory> defaultCatalogDir() async {
  final env = Platform.environment['SAROPA_SCAN_CATALOG'];
  if (env != null && env.isNotEmpty) return Directory(env);
  final uri = await Isolate.resolvePackageUri(Uri.parse('package:saropa_scan/saropa_scan.dart'));
  if (uri != null) {
    final lib = p.dirname(uri.toFilePath());
    return Directory(p.normalize(p.join(lib, '..', 'assets', 'catalog')));
  }
  return Directory(p.join(p.dirname(Platform.script.toFilePath()), '..', 'assets', 'catalog'));
}

/// Loads every `*.json` in [dir] (`{ "entries": [...] }` or a bare list).
/// Entries in later files (sorted by name) with the same id+pattern replace
/// earlier ones.
List<CatalogEntry> loadCatalog(Directory dir) {
  if (!dir.existsSync()) return <CatalogEntry>[];
  final files = dir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.json'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  final byKey = <String, CatalogEntry>{};
  for (final f in files) {
    final decoded = jsonDecode(f.readAsStringSync());
    final list = decoded is Map ? (decoded['entries'] as List<dynamic>? ?? <dynamic>[]) : decoded as List<dynamic>;
    for (final e in list) {
      final entry = CatalogEntry.fromJson(e as Map<String, dynamic>);
      byKey['${entry.id}|${entry.matcher}|${entry.pattern}'] = entry;
    }
  }
  return byKey.values.toList();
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
    final parts = p.posix.split(rel);
    final area = parts.length > 1 ? parts.first : p.posix.basenameWithoutExtension(rel);
    final result = parseString(content: f.readAsStringSync(), throwIfDiagnostics: false);
    final v = _MemberVisitor();
    result.unit.accept(v);
    final imp = 'package:$pkgName/$rel';
    for (final m in v.members) {
      out.add(CatalogEntry(
        id: '$area.${m.member}',
        util: m.owner.isEmpty ? m.member : '${m.owner}.${m.member}',
        import: imp,
        receiverType: m.receiver,
        confidence: 0.0,
        safety: 'review',
        notes: m.signature,
        matcher: 'reference',
        message: m.doc,
      ));
    }
  }
  out.sort((a, b) => a.id.compareTo(b.id) != 0 ? a.id.compareTo(b.id) : a.util.compareTo(b.util));
  return out;
}

String _pkgName(String root) {
  final pub = File(p.join(root, 'pubspec.yaml'));
  if (pub.existsSync()) {
    final m = RegExp(r'^name:\s*(\S+)', multiLine: true).firstMatch(pub.readAsStringSync());
    if (m != null) return m.group(1)!;
  }
  return p.basename(root);
}

/// Writes [entries] to `<dir>/generated.json`.
void writeGenerated(Directory dir, List<CatalogEntry> entries) {
  dir.createSync(recursive: true);
  const enc = JsonEncoder.withIndent('  ');
  File(p.join(dir.path, 'generated.json')).writeAsStringSync('${enc.convert(<String, dynamic>{
        'version': 1,
        'source': 'generated from lib/ public extension members and top-level functions',
        'entries': entries.map((e) => e.toJson()).toList(),
      })}\n');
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
