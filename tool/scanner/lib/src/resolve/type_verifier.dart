/// Optional resolved-type verification of syntactic matches.
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context.dart';
import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/file_system/overlay_file_system.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:path/path.dart' as p;

import 'syntactic_types.dart';

/// Resolves files lazily with the analyzer and answers whether the receiver
/// of a matched span has the expected static type.
class TypeVerifier {
  TypeVerifier(String root) : root = p.normalize(p.absolute(root)) {
    if (!hasPackageConfig(this.root)) {
      _synthesised = true;
      _warnings.add(
        'No .dart_tool/package_config.json under ${this.root}: run `dart pub get` '
        'in the target project. Package types will be unresolved (core types still verify).',
      );
    }
  }

  /// True when `.dart_tool/package_config.json` exists at [dir] or an ancestor.
  static bool hasPackageConfig(String dir) {
    var d = p.normalize(p.absolute(dir));
    for (var i = 0; i < 64; i++) {
      if (File(p.join(d, '.dart_tool', 'package_config.json')).existsSync())
        return true;
      final up = p.dirname(d);
      if (up == d) return false;
      d = up;
    }
    return false;
  }

  /// In-memory package config used when the project has none: an empty package
  /// map plus the project's own package (read from `pubspec.yaml`), so core types
  /// resolve and package types come back unknown. Nothing is written to disk and
  /// no network or `pub get` is involved.
  static String syntheticPackageConfig(String root) {
    String? name;
    try {
      final m = RegExp(
        r'^name:\s*([A-Za-z_]\w*)\s*$',
        multiLine: true,
      ).firstMatch(File(p.join(root, 'pubspec.yaml')).readAsStringSync());
      name = m?.group(1);
    } on Object {
      // no pubspec: no own package
    }
    final own = name == null
        ? ''
        : '{"name":"$name","rootUri":"../","packageUri":"lib/"}';
    return '{"configVersion":2,"packages":[$own]}';
  }

  bool _synthesised = false;

  final String root;
  final List<String> _warnings = <String>[];
  AnalysisContextCollection? _collection;
  final Map<String, ResolvedUnitResult?> _units =
      <String, ResolvedUnitResult?>{};

  /// Human-readable degradation notes (missing `pub get`, resolution failures).
  List<String> get warnings => List<String>.unmodifiable(_warnings);

  AnalysisContextCollection _ensureCollection() {
    final existing = _collection;
    if (existing != null) return existing;
    if (!_synthesised) {
      return _collection = AnalysisContextCollection(
        includedPaths: <String>[root],
        sdkPath: _sdkPath(),
      );
    }
    final overlay = OverlayResourceProvider(PhysicalResourceProvider.INSTANCE)
      ..setOverlay(
        p.join(root, '.dart_tool', 'package_config.json'),
        content: syntheticPackageConfig(root),
        modificationStamp: 0,
      );
    return _collection = AnalysisContextCollection(
      includedPaths: <String>[root],
      sdkPath: _sdkPath(),
      resourceProvider: overlay,
    );
  }

  AnalysisContext _contextFor(String path) {
    try {
      return _ensureCollection().contextFor(path);
    } on StateError {
      // "Unable to find the context": the file is not under any collected root
      // (excluded by analysis_options, symlinked root). Retry with a context
      // rooted at the file's own directory.
      final extra = AnalysisContextCollection(
        includedPaths: <String>[p.dirname(path)],
        sdkPath: _sdkPath(),
      );
      _extra.add(extra);
      return extra.contextFor(path);
    }
  }

  final List<AnalysisContextCollection> _extra = <AnalysisContextCollection>[];

  static bool _validSdk(String dir) => File(
        p.join(
          dir,
          'lib',
          '_internal',
          'sdk_library_metadata',
          'lib',
          'libraries.dart',
        ),
      ).existsSync();

  /// A compiled (AOT) exe cannot locate the SDK by itself. Search, in order: `DART_SDK`,
  /// `dart` on PATH (resolving symlinks; a Flutter `bin/dart` shim maps to
  /// `bin/cache/dart-sdk`), `FLUTTER_ROOT`, `flutter` on PATH, and an SDK next to the executable.
  /// Null in JIT (the analyzer finds it) or when none exists (see [sdkMissing]).
  static String? _sdkPath() {
    final env = Platform.environment['DART_SDK'];
    if (env != null && _validSdk(env)) return env;
    final exe = Platform.resolvedExecutable;
    if (p.basenameWithoutExtension(exe) == 'dart')
      return null; // JIT: the analyzer finds it
    return _findSdk();
  }

  static String? _findSdk() {
    final out = <String>[];
    final fr = Platform.environment['FLUTTER_ROOT'];
    if (fr != null && fr.isNotEmpty)
      out.add(p.join(fr, 'bin', 'cache', 'dart-sdk'));
    final sep = Platform.isWindows ? ';' : ':';
    for (final dir in (Platform.environment['PATH'] ?? '').split(sep)) {
      if (dir.isEmpty) continue;
      for (final n in Platform.isWindows
          ? <String>['dart.exe', 'dart.bat']
          : <String>['dart']) {
        final dart = File(p.join(dir, n));
        if (!dart.existsSync()) continue;
        try {
          final real = dart.resolveSymbolicLinksSync();
          out.add(p.dirname(p.dirname(real)));
          out.add(
            p.join(p.dirname(real), 'cache', 'dart-sdk'),
          ); // Flutter bin/dart shim
        } on FileSystemException {
          // ignore
        }
      }
      out.add(p.join(dir, 'cache', 'dart-sdk')); // `flutter` on PATH
    }
    final exeDir = p.dirname(Platform.resolvedExecutable);
    out
      ..add(p.join(exeDir, 'dart-sdk'))
      ..add(p.join(exeDir, '..', 'dart-sdk'));
    for (final c in out) {
      if (_validSdk(c)) return p.normalize(c);
    }
    return null;
  }

  /// True when this process cannot run the analyzer for lack of a Dart SDK
  /// (AOT executable with no SDK found). The type check then uses syntactic proofs only.
  static bool get sdkMissing {
    if (Platform.environment['SAROPA_SCAN_NO_SDK'] == '1')
      return true; // test hook
    return _sdkPath() == null &&
        p.basenameWithoutExtension(Platform.resolvedExecutable) != 'dart';
  }

  final SyntacticTypes _syntactic = SyntacticTypes();
  bool _noSdkWarned = false;

  bool? _syntacticVerdict(
    String file,
    int offset,
    int length,
    String expected,
  ) {
    try {
      final path = p.normalize(p.isAbsolute(file) ? file : p.join(root, file));
      return _syntactic.receiverMatches(
        path,
        File(path).readAsStringSync(),
        offset,
        length,
        expected,
      );
    } on Object {
      return null;
    }
  }

  Future<ResolvedUnitResult?> _unit(String file) async {
    final path = p.normalize(p.isAbsolute(file) ? file : p.join(root, file));
    if (_units.containsKey(path)) return _units[path];
    ResolvedUnitResult? out;
    try {
      final ctx = _contextFor(
        path,
      ); // one context per package; session caches elements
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
  Future<bool?> receiverMatches(
    String file,
    int offset,
    int length,
    String expectedType,
  ) async {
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
  Future<bool?> expressionMatches(
    String file,
    int offset,
    int length,
    String expectedType,
  ) async {
    final expected = baseTypeName(expectedType);
    if (expected == null) return null;
    if (expected == 'Object' || expected == 'dynamic') return true;
    if (sdkMissing) {
      if (!_noSdkWarned) {
        _noSdkWarned = true;
        _warnings.add(
          'No Dart SDK found for type resolution (set DART_SDK or put `dart`/`flutter` on PATH): '
          'using syntactic type hints (declared types and literals); other receivers stay unresolved.',
        );
      }
      return _syntacticVerdict(file, offset, length, expected);
    }
    final unit = await _unit(file);
    if (unit == null) return _syntacticVerdict(file, offset, length, expected);
    final finder = _ExactExpression(offset, offset + length);
    unit.unit.accept(finder);
    final t = finder.found?.staticType;
    final r = t == null ? null : typeMatches(t, expected);
    // Resolution could not decide (unresolved package types, dynamic): try the cheap syntactic proof.
    return r ?? _syntacticVerdict(file, offset, length, expected);
  }

  /// Releases analyzer resources.
  Future<void> dispose() async {
    final c = _collection;
    _collection = null;
    _units.clear();
    if (c != null) await c.dispose();
    for (final e in _extra) {
      await e.dispose();
    }
    _extra.clear();
  }

  /// `Iterable<T>?` -> `Iterable`; null for empty/unusable text.
  static String? baseTypeName(String t) {
    final m =
        RegExp(r'^\s*([A-Za-z_$][\w$]*(?:\.[A-Za-z_$][\w$]*)?)').firstMatch(t);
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
    if (found == null && node.end >= start && node.offset <= end)
      super.visitNode(node);
    if (found == null &&
        node is Expression &&
        node.offset == start &&
        node.end == end) found = node;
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
          if (!_c.any(
            (b) =>
                !identical(a, b) &&
                a.node.offset >= b.receiver.offset &&
                a.node.end <= b.receiver.end,
          ))
            a.receiver,
      ];
}
