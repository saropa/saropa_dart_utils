/// Builds the util reference corpus by parsing `lib/` with the analyzer.
library;

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../catalog/util_version.dart';
import '../normalize/normalize.dart';
import '../package_private.dart';
import 'util_model.dart';

/// Bump when the stored template format or the set of indexed members changes
/// (invalidates every cache). 2: members under lib/src are no longer indexed.
const int libIndexVersion = 2;

/// The serialisable index.
class LibIndexData {
  LibIndexData({
    required this.libHash,
    required this.members,
    this.version = libIndexVersion,
    this.package = 'saropa_dart_utils',
    this.generated = '',
    this.utilVersion,
    this.ulf,
  });

  factory LibIndexData.fromJson(Map<String, dynamic> j) => LibIndexData(
        version: (j['version'] as int?) ?? 0,
        libHash: (j['libHash'] as String?) ?? '',
        package: (j['package'] as String?) ?? 'saropa_dart_utils',
        generated: (j['generated'] as String?) ?? '',
        utilVersion: j['utilVersion'] as String?,
        ulf: j['ulf'] as Map<String, dynamic>?,
        members: [
          for (final m in (j['members'] as List<dynamic>? ?? const <dynamic>[]))
            UtilMember.fromJson(m as Map<String, dynamic>),
        ],
      );

  final int version;
  final String libHash;
  final String package;
  final String generated;

  /// `version:` of the saropa_dart_utils pubspec this index was built from.
  String? utilVersion;
  final List<UtilMember> members;

  /// Optional ULF candidate hashes (`UlfLibHashes.toJson`); absent in older artefacts.
  Map<String, dynamic>? ulf;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'version': version,
        'libHash': libHash,
        'package': package,
        'generated': generated,
        if (utilVersion != null) 'utilVersion': utilVersion,
        'members': members.map((m) => m.toJson()).toList(),
        if (ulf != null) 'ulf': ulf,
      };
}

/// Content hash of a `lib/` directory (paths + file contents).
String hashLibDir(String libDir) {
  final files = _dartFiles(libDir);
  final sb = StringBuffer();
  for (final f in files) {
    sb
      ..write(p.relative(f, from: libDir).replaceAll(r'\', '/'))
      ..write(':')
      ..write(sha1.convert(File(f).readAsBytesSync()))
      ..write('\n');
  }
  return sha1.convert(utf8.encode(sb.toString())).toString();
}

List<String> _dartFiles(String libDir) {
  final out = <String>[];
  for (final e in Directory(
    libDir,
  ).listSync(recursive: true, followLinks: false)) {
    if (e is File && e.path.endsWith('.dart')) out.add(e.path);
  }
  out.sort();
  return out;
}

const Set<String> _builtinNames = <String>{
  'print',
  'identical',
  'identityHashCode',
  'min',
  'max',
  'pow',
  'sqrt',
  'log',
  'exp',
  'sin',
  'cos',
  'tan',
  'atan',
  'atan2',
  'acos',
  'asin',
  'pi',
  'e',
  'ln2',
  'ln10',
  'log2e',
  'log10e',
  'sqrt2',
  'sqrt1_2',
  'debugPrint',
  'compute',
  'runtimeType',
  'hashCode',
  'jsonEncode',
  'jsonDecode',
  'base64Encode',
  'base64Decode',
  'utf8',
  'latin1',
  'stdout',
  'stderr',
  'stdin',
  'exit',
  'sleep',
  'unawaited',
  'scheduleMicrotask',
  'kDebugMode',
  'kReleaseMode',
  'kIsWeb',
  'dynamic',
  'void',
  'null',
  'true',
  'false',
  'this',
  'super',
  'int',
  'double',
  'num',
  'bool',
  'identity',
};

class _FileInfo {
  _FileInfo(this.rel, this.source, this.unit);
  final String rel;
  final String source;
  final CompilationUnit unit;
  final List<String> imports =
      <String>[]; // resolved rel paths (lib-relative) or raw uris
  bool directFlutter = false;
}

/// Parses a lib directory into a [LibIndexData].
class LibIndexBuilder {
  LibIndexBuilder({this.packageName = 'saropa_dart_utils', this.onProgress});

  final String packageName;
  final void Function(int done, int total, String file)? onProgress;

  /// Barrel file name relative to `lib/`.
  String get barrel => '$packageName.dart';

  LibIndexData build(String libDir) {
    final files = _dartFiles(libDir);
    final infos = <String, _FileInfo>{};
    var done = 0;
    for (final f in files) {
      final rel = p.relative(f, from: libDir).replaceAll(r'\', '/');
      String src;
      try {
        src = File(f).readAsStringSync();
      } on Object {
        continue;
      }
      final r = parseString(content: src, throwIfDiagnostics: false);
      infos[rel] = _FileInfo(rel, src, r.unit);
      onProgress?.call(++done, files.length, rel);
    }
    final topLevelNames = <String>{};
    final exportEdges = <String, List<_Export>>{};
    for (final fi in infos.values) {
      _collectDirectives(fi, infos, exportEdges);
      for (final d in fi.unit.declarations) {
        if (d is FunctionDeclaration) topLevelNames.add(d.name.lexeme);
        if (d is TopLevelVariableDeclaration) {
          for (final v in d.variables.variables) {
            topLevelNames.add(v.name.lexeme);
          }
        }
      }
    }
    final flutterFiles = _flutterClosure(infos);
    final barrelAllowed = _barrelClosure(exportEdges, infos);

    final members = <UtilMember>[];
    for (final fi in infos.values) {
      // lib/src is private to the package: suggesting its members would tell a
      // consumer to import a package:.../src/ URI. The files stay in [infos], so
      // imports through them still resolve above.
      if (isPackagePrivate(fi.rel)) continue;
      final category = fi.rel.contains('/')
          ? fi.rel.substring(0, fi.rel.indexOf('/'))
          : 'core';
      final isFlutter = flutterFiles.contains(fi.rel);
      for (final d in fi.unit.declarations) {
        if (d is ExtensionDeclaration) {
          final name = d.name?.lexeme;
          if (name == null || name.startsWith('_')) continue;
          final on = d.onClause?.extendedType.toSource() ?? '';
          final extTp = <String>[
            for (final t
                in d.typeParameters?.typeParameters ?? const <TypeParameter>[])
              t.name.lexeme,
          ];
          final staticNames = <String>{};
          for (final m in d.members) {
            if (m is MethodDeclaration && m.isStatic)
              staticNames.add(m.name.lexeme);
            if (m is FieldDeclaration && m.isStatic) {
              for (final v in m.fields.variables) {
                staticNames.add(v.name.lexeme);
              }
            }
          }
          for (final m in d.members) {
            if (m is! MethodDeclaration) continue;
            final u = _member(
              m,
              fi,
              category,
              name,
              on,
              extTp,
              staticNames,
              topLevelNames,
              isFlutter,
              barrelAllowed,
            );
            if (u != null) members.add(u);
          }
        } else if (d is ClassDeclaration ||
            d is MixinDeclaration ||
            d is EnumDeclaration) {
          final String name;
          final List<ClassMember> body;
          if (d is ClassDeclaration) {
            name = d.name.lexeme;
            body = d.members;
          } else if (d is MixinDeclaration) {
            name = d.name.lexeme;
            body = d.members;
          } else {
            d as EnumDeclaration;
            name = d.name.lexeme;
            body = d.members;
          }
          if (name.startsWith('_')) continue;
          final staticNames = <String>{};
          for (final m in body) {
            if (m is MethodDeclaration && m.isStatic)
              staticNames.add(m.name.lexeme);
            if (m is FieldDeclaration && m.isStatic) {
              for (final v in m.fields.variables) {
                staticNames.add(v.name.lexeme);
              }
            }
          }
          for (final m in body) {
            if (m is! MethodDeclaration || !m.isStatic) continue;
            final u = _member(
              m,
              fi,
              category,
              name,
              '',
              const <String>[],
              staticNames,
              topLevelNames,
              isFlutter,
              barrelAllowed,
            );
            if (u != null) members.add(u);
          }
        } else if (d is FunctionDeclaration) {
          if (d.name.lexeme.startsWith('_')) continue;
          final u = _function(
            d,
            fi,
            category,
            topLevelNames,
            isFlutter,
            barrelAllowed,
          );
          if (u != null) members.add(u);
        }
      }
    }
    members.sort((a, b) => a.id.compareTo(b.id));
    // Version awareness: the util version this index describes and, where
    // derivable, the version each member first shipped in.
    final pkgRoot = utilPackageRootOfLib(libDir);
    if (pkgRoot != null) {
      final since = SinceResolver(pkgRoot);
      for (final m in members) {
        m.since = since.sinceFor(
          container: m.container,
          name: m.name,
          file: m.file,
        );
      }
    }
    return LibIndexData(
      libHash: hashLibDir(libDir),
      members: members,
      package: packageName,
      generated: DateTime.now().toUtc().toIso8601String(),
      utilVersion: pkgRoot == null ? null : readPubspecVersion(pkgRoot),
    );
  }

  // ---- directives ---------------------------------------------------------

  void _collectDirectives(
    _FileInfo fi,
    Map<String, _FileInfo> infos,
    Map<String, List<_Export>> edges,
  ) {
    for (final d in fi.unit.directives) {
      if (d is! NamespaceDirective) continue;
      final uri = d.uri.stringValue ?? '';
      if (uri.startsWith('package:flutter') || uri == 'dart:ui')
        fi.directFlutter = true;
      String? target;
      if (!uri.contains(':')) {
        target = p.posix.normalize(p.posix.join(p.posix.dirname(fi.rel), uri));
      } else if (uri.startsWith('package:$packageName/')) {
        target = uri.substring('package:$packageName/'.length);
      }
      if (target != null && infos.containsKey(target)) fi.imports.add(target);
      if (d is ExportDirective && target != null && infos.containsKey(target)) {
        Set<String>? show;
        Set<String>? hide;
        for (final c in d.combinators) {
          if (c is ShowCombinator) {
            show = {...?show, ...c.shownNames.map((e) => e.name)};
          } else if (c is HideCombinator) {
            hide = {...?hide, ...c.hiddenNames.map((e) => e.name)};
          }
        }
        (edges[fi.rel] ??= <_Export>[]).add(_Export(target, show, hide));
      }
    }
  }

  Set<String> _flutterClosure(Map<String, _FileInfo> infos) {
    final out = <String>{
      for (final f in infos.values)
        if (f.directFlutter) f.rel,
    };
    var changed = true;
    while (changed) {
      changed = false;
      for (final f in infos.values) {
        if (out.contains(f.rel)) continue;
        if (f.imports.any(out.contains)) {
          out.add(f.rel);
          changed = true;
        }
      }
    }
    return out;
  }

  /// file -> (show set | null, hide set | null) for files reachable by exports
  /// from the barrel.
  Map<String, _Filter> _barrelClosure(
    Map<String, List<_Export>> edges,
    Map<String, _FileInfo> infos,
  ) {
    final out = <String, _Filter>{};
    if (!infos.containsKey(barrel)) return out;
    out[barrel] = const _Filter(null, null);
    final queue = <String>[barrel];
    while (queue.isNotEmpty) {
      final cur = queue.removeLast();
      for (final e in edges[cur] ?? const <_Export>[]) {
        if (out.containsKey(e.target)) continue;
        out[e.target] = _Filter(e.show, e.hide);
        queue.add(e.target);
      }
    }
    return out;
  }

  bool _exported(Map<String, _Filter> allowed, String file, String topName) {
    final f = allowed[file];
    if (f == null) return false;
    if (f.show != null && !f.show!.contains(topName)) return false;
    if (f.hide != null && f.hide!.contains(topName)) return false;
    return true;
  }

  // ---- members ------------------------------------------------------------

  UtilMember? _member(
    MethodDeclaration m,
    _FileInfo fi,
    String category,
    String container,
    String on,
    List<String> extTp,
    Set<String> staticNames,
    Set<String> topLevel,
    bool flutter,
    Map<String, _Filter> barrelAllowed,
  ) {
    final name = m.name.lexeme;
    if (name.startsWith('_') || m.isOperator || m.isSetter || m.isAbstract)
      return null;
    if (_hasAnnotation(m.metadata, const {
      'visibleForTesting',
      'internal',
      'protected',
    })) return null;
    final isStatic = m.isStatic;
    final kind = m.isGetter
        ? (isStatic ? UtilKind.staticMethod : UtilKind.getter)
        : (isStatic ? UtilKind.staticMethod : UtilKind.method);
    return _assemble(
      fi: fi,
      category: category,
      container: container,
      name: name,
      kind: kind,
      on: isStatic ? '' : on,
      typeParams: <String>[
        ...extTp,
        ...?m.typeParameters?.typeParameters.map((t) => t.name.lexeme),
      ],
      params: m.parameters,
      returnType: m.returnType?.toSource() ?? 'dynamic',
      body: m.body,
      metadata: m.metadata,
      doc: m.documentationComment,
      staticNames: staticNames,
      topLevel: topLevel,
      flutter: flutter,
      barrelAllowed: barrelAllowed,
      topName: container,
      isGetter: m.isGetter,
    );
  }

  UtilMember? _function(
    FunctionDeclaration d,
    _FileInfo fi,
    String category,
    Set<String> topLevel,
    bool flutter,
    Map<String, _Filter> barrelAllowed,
  ) {
    if (d.isGetter || d.isSetter) return null;
    if (_hasAnnotation(d.metadata, const {'visibleForTesting', 'internal'}))
      return null;
    final fe = d.functionExpression;
    return _assemble(
      fi: fi,
      category: category,
      container: '',
      name: d.name.lexeme,
      kind: UtilKind.function,
      on: '',
      typeParams: <String>[
        ...?fe.typeParameters?.typeParameters.map((t) => t.name.lexeme),
      ],
      params: fe.parameters,
      returnType: d.returnType?.toSource() ?? 'dynamic',
      body: fe.body,
      metadata: d.metadata,
      doc: d.documentationComment,
      staticNames: const <String>{},
      topLevel: topLevel,
      flutter: flutter,
      barrelAllowed: barrelAllowed,
      topName: d.name.lexeme,
      isGetter: false,
    );
  }

  bool _hasAnnotation(NodeList<Annotation> md, Set<String> names) =>
      md.any((a) => names.contains(a.name.name));

  UtilMember? _assemble({
    required _FileInfo fi,
    required String category,
    required String container,
    required String name,
    required UtilKind kind,
    required String on,
    required List<String> typeParams,
    required FormalParameterList? params,
    required String returnType,
    required FunctionBody body,
    required NodeList<Annotation> metadata,
    required Comment? doc,
    required Set<String> staticNames,
    required Set<String> topLevel,
    required bool flutter,
    required Map<String, _Filter> barrelAllowed,
    required String topName,
    required bool isGetter,
  }) {
    if (body is EmptyFunctionBody || body is NativeFunctionBody) return null;
    final deprecated = _hasAnnotation(metadata, const {
      'Deprecated',
      'deprecated',
    });
    final plist = <UtilParam>[];
    var unsupported = '';
    for (final fp in params?.parameters ?? const <FormalParameter>[]) {
      final inner = fp is DefaultFormalParameter ? fp.parameter : fp;
      final def =
          fp is DefaultFormalParameter ? fp.defaultValue?.toSource() : null;
      if (inner is! SimpleFormalParameter) {
        unsupported = 'complex-parameter';
        break;
      }
      final pn = inner.name?.lexeme;
      if (pn == null) {
        unsupported = 'unnamed-parameter';
        break;
      }
      plist.add(
        UtilParam(
          name: pn,
          type: inner.type?.toSource() ?? 'dynamic',
          named: fp.isNamed,
          required: fp.isRequired,
          defaultText: def,
        ),
      );
    }
    final isAsync = body.isAsynchronous || body.isGenerator;
    final hasRecv = kind == UtilKind.method || kind == UtilKind.getter;
    final docText = _docSummary(doc);

    var bodyText = '';
    var bodyIsExpr = true;
    var matchable = unsupported.isEmpty;
    var skip = unsupported;
    var tokens = <String>[];
    var lits = <int, String>{};
    var holes = <int>[];
    final paramRename = <String, String>{
      for (var i = 0; i < plist.length; i++)
        if (unrenamedNames.contains(plist[i].name)) plist[i].name: '__p$i',
    };
    final allNames = <String>[
      if (hasRecv) '__recv',
      for (final x in plist) paramRename[x.name] ?? x.name,
    ];
    if (matchable && isAsync) {
      matchable = false;
      skip = 'async';
    }
    if (matchable && (returnType == 'void' || returnType == 'Future<void>')) {
      matchable = false;
      skip = 'void';
    }
    if (matchable && plist.any((x) => x.name == '__recv')) {
      matchable = false;
      skip = 'reserved-name';
    }
    // Rewrite the body (implicit receiver -> __recv).
    final bodyNode = body is ExpressionFunctionBody ? body.expression : body;
    final rewritten = _rewrite(
      bodyNode,
      fi.source,
      hasRecv,
      plist.map((x) => x.name).toSet(),
      staticNames,
      topLevel,
      onSupportsThis: on.isNotEmpty,
      paramRename: paramRename,
    );
    if (rewritten == null) {
      matchable = false;
      skip = skip.isEmpty ? 'unsupported-body' : skip;
      bodyText = bodyNode.toSource();
      bodyIsExpr = body is ExpressionFunctionBody;
    } else {
      bodyText = rewritten.text;
      bodyIsExpr = body is ExpressionFunctionBody;
      if (rewritten.shadow && matchable) {
        matchable = false;
        skip = 'shadowed-parameter';
      }
      if (body is BlockFunctionBody) {
        final stmts = body.block.statements;
        if (stmts.length == 1 &&
            stmts.single is ReturnStatement &&
            (stmts.single as ReturnStatement).expression != null) {
          final rs = stmts.single as ReturnStatement;
          final inner = _rewrite(
            rs.expression!,
            fi.source,
            hasRecv,
            plist.map((x) => x.name).toSet(),
            staticNames,
            topLevel,
            onSupportsThis: on.isNotEmpty,
            paramRename: paramRename,
          );
          if (inner != null) {
            bodyText = inner.text;
            bodyIsExpr = true;
          }
        } else if (matchable) {
          final last = stmts.isEmpty ? null : stmts.last;
          if (last is! ReturnStatement || last.expression == null) {
            matchable = false;
            skip = 'no-final-return';
          }
        }
      }
    }
    if (matchable) {
      final header =
          'dynamic __t(${allNames.map((n) => 'dynamic $n').join(', ')}) ';
      final String src;
      final int from;
      if (bodyIsExpr) {
        src = '$header=> $bodyText;';
        from = header.length + 3;
      } else {
        src = '$header$bodyText';
        from = header.length + 1;
      }
      final unit = normalizeSource(src);
      if (unit.hasErrors) {
        matchable = false;
        skip = 'parse-error';
      } else {
        var toks = unit.tokens.where((t) => t.offset >= from).toList();
        if (toks.isNotEmpty)
          toks = toks.sublist(0, toks.length - 1); // closing ';' or '}'
        for (var i = 0; i < toks.length; i++) {
          final t = toks[i];
          tokens.add(t.text);
          var h = -1;
          if (localTokenRe.hasMatch(t.text)) {
            // tryParse: an unparseable index leaves h = -1 (not a hole).
            final k = int.tryParse(t.text.substring(1));
            if (k != null && k < allNames.length) h = k;
          }
          holes.add(h);
          if (isLiteralText(t.text))
            lits[i] = litValue(src.substring(t.offset, t.end));
        }
        if (tokens.length < 2) {
          matchable = false;
          skip = 'tiny';
        }
      }
    }
    if (!matchable) {
      tokens = <String>[];
      lits = <int, String>{};
      holes = <int>[];
    }
    final rel = fi.rel;
    final exported = _exported(barrelAllowed, rel, topName) ||
        _exportedViaBarrelChain(barrelAllowed, rel, topName);
    final uri = exported
        ? 'package:$packageName/$packageName.dart'
        : 'package:$packageName/$rel';
    return UtilMember(
      id: '$rel#${container.isEmpty ? '' : '$container.'}$name${plistSig(plist)}',
      category: category,
      name: name,
      kind: kind,
      container: container,
      receiverType: on,
      params: plist,
      returnType: returnType,
      file: rel,
      importUri: uri,
      body: bodyText,
      bodyIsExpr: bodyIsExpr,
      isAsync: isAsync,
      doc: docText,
      flutter: flutter,
      deprecated: deprecated,
      matchable: matchable,
      skipReason: skip,
      tokens: tokens,
      lits: lits,
      holeOfToken: holes,
      exportedFromBarrel: exported,
      typeParams: typeParams,
    );
  }

  bool _exportedViaBarrelChain(Map<String, _Filter> a, String f, String n) =>
      false;

  String plistSig(List<UtilParam> ps) => '(${ps.map((e) => e.name).join(',')})';

  String _docSummary(Comment? c) {
    if (c == null) return '';
    final lines = <String>[];
    for (final t in c.tokens) {
      var l = t.lexeme.trim();
      if (l.startsWith('///')) l = l.substring(3).trim();
      if (l.startsWith('/**')) l = l.substring(3).trim();
      if (l.isEmpty) {
        if (lines.isNotEmpty) break;
        continue;
      }
      lines.add(l);
    }
    var s = lines.join(' ');
    final dot = s.indexOf('. ');
    if (dot > 0) s = s.substring(0, dot + 1);
    return s.length > 200 ? '${s.substring(0, 197)}...' : s;
  }

  _Rewritten? _rewrite(
    AstNode node,
    String source,
    bool hasRecv,
    Set<String> paramNames,
    Set<String> staticNames,
    Set<String> topLevel, {
    required bool onSupportsThis,
    Map<String, String> paramRename = const <String, String>{},
  }) {
    final declared = _DeclCollector();
    node.accept(declared);
    final shadow = declared.names.any(paramNames.contains);
    final edits = <(int, int, String)>[];
    final renames = <String, String>{...paramRename};
    for (final n in declared.names) {
      if (unrenamedNames.contains(n) && !paramNames.contains(n))
        renames[n] = '__l${renames.length}';
    }
    for (final t in declared.declTokens) {
      final r = renames[t.lexeme];
      if (r != null) edits.add((t.offset, t.end, r));
    }
    final v = _ThisVisitor(
      renames: renames,
      hasRecv: hasRecv && onSupportsThis,
      locals: {...declared.names, ...paramNames},
      staticNames: staticNames,
      topLevel: topLevel,
      edits: edits,
    );
    node.accept(v);
    if (v.unsupported) return null;
    var text = source.substring(node.offset, node.end);
    edits.sort((a, b) => b.$1.compareTo(a.$1));
    for (final e in edits) {
      text = text.replaceRange(e.$1 - node.offset, e.$2 - node.offset, e.$3);
    }
    return _Rewritten(text, shadow);
  }
}

class _Rewritten {
  _Rewritten(this.text, this.shadow);
  final String text;
  final bool shadow;
}

class _Export {
  _Export(this.target, this.show, this.hide);
  final String target;
  final Set<String>? show;
  final Set<String>? hide;
}

class _Filter {
  const _Filter(this.show, this.hide);
  final Set<String>? show;
  final Set<String>? hide;
}

class _DeclCollector extends RecursiveAstVisitor<void> {
  final Set<String> names = <String>{};
  final List<Token> declTokens = <Token>[];

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    names.add(node.name.lexeme);
    declTokens.add(node.name);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    names.add(node.name.lexeme);
    declTokens.add(node.name);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter node) {
    final n = node.name;
    if (n != null) {
      names.add(n.lexeme);
      declTokens.add(n);
    }
    super.visitSimpleFormalParameter(node);
  }

  @override
  void visitCatchClause(CatchClause node) {
    final e = node.exceptionParameter;
    final s = node.stackTraceParameter;
    if (e != null) {
      names.add(e.name.lexeme);
      declTokens.add(e.name);
    }
    if (s != null) {
      names.add(s.name.lexeme);
      declTokens.add(s.name);
    }
    super.visitCatchClause(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    names.add(node.name.lexeme);
    declTokens.add(node.name);
    super.visitDeclaredVariablePattern(node);
  }

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement node) {
    names.add(node.functionDeclaration.name.lexeme);
    super.visitFunctionDeclarationStatement(node);
  }
}

class _ThisVisitor extends RecursiveAstVisitor<void> {
  _ThisVisitor({
    required this.renames,
    required this.hasRecv,
    required this.locals,
    required this.staticNames,
    required this.topLevel,
    required this.edits,
  });

  final Map<String, String> renames;
  final bool hasRecv;
  final Set<String> locals;
  final Set<String> staticNames;
  final Set<String> topLevel;
  final List<(int, int, String)> edits;
  bool unsupported = false;

  @override
  void visitSuperExpression(SuperExpression node) {
    unsupported = true;
  }

  @override
  void visitThisExpression(ThisExpression node) {
    if (!hasRecv) {
      unsupported = true;
      return;
    }
    edits.add((node.offset, node.end, '__recv'));
  }

  bool _isImplicit(String name) {
    if (!hasRecv) return false;
    if (locals.contains(name) ||
        staticNames.contains(name) ||
        topLevel.contains(name)) return false;
    if (_builtinNames.contains(name)) return false;
    final c = name.codeUnitAt(0);
    if (c >= 0x41 && c <= 0x5a) return false; // Type or Constant-like
    return true;
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final par = node.parent;
    if (par is PrefixedIdentifier && par.identifier == node) return;
    if (par is PropertyAccess && par.propertyName == node) return;
    if (par is MethodInvocation &&
        par.methodName == node &&
        (par.target != null || par.isCascaded)) return;
    if (par is Label) return;
    if (par is ConstructorFieldInitializer) return;
    if (par is Annotation || par is ConstructorName) return;
    if (par is AssignmentExpression && par.leftHandSide == node) {
      if (_isImplicit(node.name)) unsupported = true;
      return;
    }
    final rn = renames[node.name];
    if (rn != null) {
      if (par is InterpolationExpression &&
          par.leftBracket.type == TokenType.STRING_INTERPOLATION_IDENTIFIER) {
        edits.add((par.offset, par.end, '\${$rn}'));
      } else {
        edits.add((node.offset, node.end, rn));
      }
      return;
    }
    if (!_isImplicit(node.name)) return;
    if (par is InterpolationExpression &&
        par.leftBracket.type == TokenType.STRING_INTERPOLATION_IDENTIFIER) {
      edits.add((par.offset, par.end, '\${__recv.${node.name}}'));
      return;
    }
    edits.add((node.offset, node.end, '__recv.${node.name}'));
  }
}
