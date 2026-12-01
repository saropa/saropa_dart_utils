/// Optional resolved-type verification of syntactic matches.
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:path/path.dart' as p;

/// Resolves files lazily with the analyzer and answers whether the receiver
/// of a matched span has the expected static type.
class TypeVerifier {
  TypeVerifier(String root) : root = p.normalize(p.absolute(root)) {
    if (!File(p.join(this.root, '.dart_tool', 'package_config.json')).existsSync()) {
      _warnings.add('No .dart_tool/package_config.json under ${this.root}: run `dart pub get` '
          'in the target project. Package types will be unresolved (core types still verify).');
    }
  }

  final String root;
  final List<String> _warnings = <String>[];
  AnalysisContextCollection? _collection;
  final Map<String, ResolvedUnitResult?> _units = <String, ResolvedUnitResult?>{};

  /// Human-readable degradation notes (missing `pub get`, resolution failures).
  List<String> get warnings => List<String>.unmodifiable(_warnings);

  AnalysisContextCollection _ensureCollection() =>
      _collection ??= AnalysisContextCollection(includedPaths: <String>[root], sdkPath: _sdkPath());

  /// A compiled exe cannot locate the SDK by itself: derive it from `dart` on PATH.
  static String? _sdkPath() {
    final env = Platform.environment['DART_SDK'];
    if (env != null && File(p.join(env, 'lib', '_internal', 'sdk_library_metadata', 'lib', 'libraries.dart')).existsSync()) {
      return env;
    }
    final exe = Platform.resolvedExecutable;
    if (p.basenameWithoutExtension(exe) == 'dart') return null; // JIT: the analyzer finds it
    final sep = Platform.isWindows ? ';' : ':';
    for (final dir in (Platform.environment['PATH'] ?? '').split(sep)) {
      final dart = File(p.join(dir, Platform.isWindows ? 'dart.exe' : 'dart'));
      if (dart.existsSync()) {
        final sdk = p.dirname(p.dirname(dart.resolveSymbolicLinksSync()));
        if (Directory(p.join(sdk, 'lib', '_internal')).existsSync()) return sdk;
      }
    }
    return null;
  }

  Future<ResolvedUnitResult?> _unit(String file) async {
    final path = p.normalize(p.isAbsolute(file) ? file : p.join(root, file));
    if (_units.containsKey(path)) return _units[path];
    ResolvedUnitResult? out;
    try {
      final ctx = _ensureCollection().contextFor(path); // one context per package; session caches elements
      final r = await ctx.currentSession.getResolvedUnit(path);
      if (r is ResolvedUnitResult) out = r;
    } on Object catch (e) {
      _warnings.add('Could not resolve $path: $e');
    }
    return _units[path] = out;
  }

  /// True when the receiver(s) within `[offset, offset+length)` have a static
  /// type matching [expectedType]; false when provably not; null when unknown
  /// (unresolved, dynamic, no receiver found, or unparsable expectation).
  Future<bool?> receiverMatches(String file, int offset, int length, String expectedType) async {
    final expected = baseTypeName(expectedType);
    if (expected == null) return null;
    if (expected == 'Object' || expected == 'dynamic') return true;
    final unit = await _unit(file);
    if (unit == null) return null;
    final collector = _ReceiverCollector(offset, offset + length);
    unit.unit.accept(collector);
    final receivers = collector.outermost();
    if (receivers.isEmpty) return null;
    var anyFalse = false;
    for (final r in receivers) {
      final t = r.staticType;
      if (t == null) continue;
      final m = typeMatches(t, expected);
      if (m == true) return true;
      if (m == false) anyFalse = true;
    }
    return anyFalse ? false : null;
  }

  /// Like [receiverMatches] but for a range that is exactly the receiver
  /// expression itself (what `CatalogMatcher.scanSourceDetailed` records as
  /// `receiverOffset`/`receiverLength`). True/false/null as in [receiverMatches].
  Future<bool?> expressionMatches(String file, int offset, int length, String expectedType) async {
    final expected = baseTypeName(expectedType);
    if (expected == null) return null;
    if (expected == 'Object' || expected == 'dynamic') return true;
    final unit = await _unit(file);
    if (unit == null) return null;
    final finder = _ExactExpression(offset, offset + length);
    unit.unit.accept(finder);
    final t = finder.found?.staticType;
    return t == null ? null : typeMatches(t, expected);
  }

  /// Releases analyzer resources.
  Future<void> dispose() async {
    final c = _collection;
    _collection = null;
    _units.clear();
    if (c != null) await c.dispose();
  }

  /// `Iterable<T>?` -> `Iterable`; null for empty/unusable text.
  static String? baseTypeName(String t) {
    final m = RegExp(r'^\s*([A-Za-z_$][\w$]*(?:\.[A-Za-z_$][\w$]*)?)').firstMatch(t);
    if (m == null) return null;
    final n = m.group(1)!;
    return n.contains('.') ? n.split('.').last : n;
  }

  /// null = unknown (dynamic / invalid / never).
  static bool? typeMatches(DartType type, String expected) {
    var t = type;
    for (var i = 0; t is TypeParameterType && i < 8; i++) {
      t = t.bound;
    }
    if (t is DynamicType || t is InvalidType || t is NeverType) return null;
    if (t is InterfaceType) {
      if (baseTypeName(t.getDisplayString()) == expected) return true;
      for (final s in t.allSupertypes) {
        if (baseTypeName(s.getDisplayString()) == expected) return true;
      }
      return false;
    }
    if (t is VoidType) return false;
    return baseTypeName(t.getDisplayString()) == expected ? true : false;
  }
}

class _ExactExpression extends GeneralizingAstVisitor<void> {
  _ExactExpression(this.start, this.end);
  final int start;
  final int end;
  Expression? found;

  @override
  void visitNode(AstNode node) {
    if (found == null && node.end >= start && node.offset <= end) super.visitNode(node);
    if (found == null && node is Expression && node.offset == start && node.end == end) found = node;
  }
}

class _Cand {
  _Cand(this.node, this.receiver);
  final AstNode node;
  final Expression receiver;
}

class _ReceiverCollector extends RecursiveAstVisitor<void> {
  _ReceiverCollector(this.start, this.end);
  final int start;
  final int end;
  final List<_Cand> _c = <_Cand>[];

  bool _in(AstNode n) => n.offset >= start && n.end <= end;

  void _add(AstNode n, Expression? r) {
    if (r != null && _in(n)) _c.add(_Cand(n, r));
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    _add(node, node.realTarget);
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    _add(node, node.prefix);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    _add(node, node.realTarget);
    super.visitMethodInvocation(node);
  }

  @override
  void visitIndexExpression(IndexExpression node) {
    _add(node, node.realTarget);
    super.visitIndexExpression(node);
  }

  /// Drops candidates nested inside another candidate's receiver.
  List<Expression> outermost() => <Expression>[
        for (final a in _c)
          if (!_c.any((b) => !identical(a, b) && a.node.offset >= b.receiver.offset && a.node.end <= b.receiver.end))
            a.receiver,
      ];
}
