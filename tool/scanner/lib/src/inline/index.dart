/// Function index with syntactic call resolution and SCC detection.
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'model.dart';

/// Result of resolving one call site.
class Resolved {
  const Resolved(this.fn, this.receiver, this.how);
  final FnDef fn;

  /// Source node of the receiver when the call is `recv.name()` on an
  /// extension member; null for implicit/`this` receivers.
  final Expression? receiver;

  /// `scope` (same owner/file), `unique-name` (name-resolved only, unverified
  /// against types) or `static`.
  final String how;
}

/// Optional hook for a resolved (analyzer element based) mode.
typedef CalleeResolver = FnDef? Function(MethodInvocation call, FnDef context);

/// Index of every function/method of a set of Dart sources.
class FnIndex {
  FnIndex(this.label);
  final String label;
  final List<FnDef> fns = <FnDef>[];
  final Map<String, List<FnDef>> byName = <String, List<FnDef>>{};
  final Map<String, FnDef> byId = <String, FnDef>{};
  final Map<String, List<FnDef>> byOwner = <String, List<FnDef>>{};

  /// Optional resolved-mode override; consulted first.
  CalleeResolver? resolver;

  /// Names of top-level functions/consts (never treated as implicit-this).
  final Set<String> topLevelNames = <String>{};

  /// SCC id per fn id (same id = mutual recursion or self recursion).
  final Map<String, int> scc = <String, int>{};
  final Set<String> recursive = <String>{};
  final Map<String, Set<String>> callGraph = <String, Set<String>>{};
  int filesParsed = 0;

  /// Adds one file (comments are blanked so spliced text stays safe).
  void addSource(String path, String source) {
    final res = parseString(content: source, throwIfDiagnostics: false);
    filesParsed++;
    final clean = _blankComments(source, res.unit);
    final v = _Collect(this, path, clean);
    res.unit.accept(v);
  }

  void _add(FnDef f) {
    if (byId.containsKey(f.id)) return;
    fns.add(f);
    byId[f.id] = f;
    byName.putIfAbsent(f.name, () => <FnDef>[]).add(f);
    if (f.owner != null) byOwner.putIfAbsent(f.owner!, () => <FnDef>[]).add(f);
  }

  FnDef? _unique(Iterable<FnDef> c) {
    final l = c.toList();
    return l.length == 1 ? l.first : null;
  }

  /// Syntactic name resolution (see plans/scanner/unified/06 for limits).
  Resolved? resolve(MethodInvocation call, FnDef ctx) {
    final r = resolver?.call(call, ctx);
    if (r != null) return Resolved(r, null, 'resolved');
    final name = call.methodName.name;
    final target = call.target;
    final cands = byName[name] ?? const <FnDef>[];
    if (cands.isEmpty) return null;
    if (target == null || target is ThisExpression) {
      if (ctx.owner != null) {
        final sib = _unique(
          cands.where((c) => c.owner == ctx.owner && c.file == ctx.file),
        );
        if (sib != null && (!sib.needsReceiver || ctx.needsReceiver))
          return Resolved(sib, null, 'scope');
      }
      if (target == null) {
        final tops = cands.where((c) => c.kind == OwnerKind.top);
        final sameFile = _unique(tops.where((c) => c.file == ctx.file));
        if (sameFile != null) return Resolved(sameFile, null, 'scope');
        if (!name.startsWith('_')) {
          final u = _unique(tops);
          if (u != null) return Resolved(u, null, 'unique-name');
        }
      }
      return null;
    }
    if (target is SimpleIdentifier &&
        target.name.isNotEmpty &&
        _isUpper(target.name)) {
      final st = _unique(
        cands.where((c) => c.owner == target.name && c.isStatic),
      );
      if (st != null && (!st.isPrivate || st.file == ctx.file))
        return Resolved(st, null, 'static');
    }
    if (name.startsWith('_')) {
      final e = _unique(
        cands.where((c) => c.needsReceiver && c.file == ctx.file),
      );
      if (e != null && cands.every((c) => c.needsReceiver))
        return Resolved(e, target, 'unique-name');
      return null;
    }
    // Receiver call: only if every same-named member is an extension member
    // (so a class method of the same name cannot be the real target).
    if (cands.every((c) => c.needsReceiver)) {
      final e = _unique(cands);
      if (e != null) return Resolved(e, target, 'unique-name');
    }
    return null;
  }

  static bool _isUpper(String s) {
    final c = s.codeUnitAt(0);
    return c >= 65 && c <= 90;
  }

  /// Builds the call graph and Tarjan SCCs. Call after all sources are added.
  void finish() {
    for (final f in fns) {
      final out = <String>{};
      if (f.unsupported == null) {
        final unit = parseString(
          content: canonicalText(f),
          throwIfDiagnostics: false,
        ).unit;
        unit.accept(
          _Calls((m) {
            final r = resolve(m, f);
            if (r != null) out.add(r.fn.id);
          }),
        );
      }
      callGraph[f.id] = out;
    }
    // Tarjan.
    var counter = 0;
    var sccN = 0;
    final idx = <String, int>{};
    final low = <String, int>{};
    final on = <String>{};
    final stack = <String>[];
    void strong(String v) {
      idx[v] = low[v] = counter++;
      stack.add(v);
      on.add(v);
      for (final w in callGraph[v] ?? const <String>{}) {
        if (!idx.containsKey(w)) {
          strong(w);
          low[v] = low[v]! < low[w]! ? low[v]! : low[w]!;
        } else if (on.contains(w)) {
          low[v] = low[v]! < idx[w]! ? low[v]! : idx[w]!;
        }
      }
      if (low[v] == idx[v]) {
        final members = <String>[];
        String w;
        do {
          w = stack.removeLast();
          on.remove(w);
          scc[w] = sccN;
          members.add(w);
        } while (w != v);
        if (members.length > 1 || (callGraph[v]?.contains(v) ?? false))
          recursive.addAll(members);
        sccN++;
      }
    }

    for (final f in fns) {
      if (!idx.containsKey(f.id)) strong(f.id);
    }
  }

  /// True when [a] and [b] are in one recursion cycle.
  bool sameCycle(FnDef a, FnDef b) =>
      scc[a.id] == scc[b.id] && recursive.contains(a.id);

  /// Callers (by resolved id) of every function.
  Map<String, Set<String>> callersMap() {
    final m = <String, Set<String>>{};
    callGraph.forEach((k, v) {
      for (final c in v) {
        m.putIfAbsent(c, () => <String>{}).add(k);
      }
    });
    return m;
  }
}

/// Canonical wrapper source of a function (params untyped, body in a block).
String canonicalText(FnDef f) =>
    'void f(${f.params.map((p) => p.name).join(', ')}) {\n${f.bodyText}\n}';

String _blankComments(String src, CompilationUnit unit) {
  final chars = src.codeUnits.toList();
  for (Token? c = unit.beginToken; c != null; c = c.isEof ? null : c.next) {
    for (Token? cm = c.precedingComments; cm != null; cm = cm.next) {
      for (var i = cm.offset; i < cm.end && i < chars.length; i++) {
        if (chars[i] != 10) chars[i] = 32;
      }
    }
  }
  return String.fromCharCodes(chars);
}

class _Calls extends RecursiveAstVisitor<void> {
  _Calls(this.on);
  final void Function(MethodInvocation) on;
  @override
  void visitMethodInvocation(MethodInvocation node) {
    on(node);
    super.visitMethodInvocation(node);
  }
}

class _Collect extends RecursiveAstVisitor<void> {
  _Collect(this.ix, this.path, this.src);
  final FnIndex ix;
  final String path;
  final String src;
  String? _owner;
  OwnerKind _kind = OwnerKind.top;

  void _owned(String? name, OwnerKind kind, AstNode n) {
    final po = _owner;
    final pk = _kind;
    _owner = name ?? '<unnamed-ext>';
    _kind = kind;
    n.visitChildren(this);
    _owner = po;
    _kind = pk;
  }

  @override
  void visitClassDeclaration(ClassDeclaration node) =>
      _owned(node.name.lexeme, OwnerKind.classLike, node);
  @override
  void visitMixinDeclaration(MixinDeclaration node) =>
      _owned(node.name.lexeme, OwnerKind.classLike, node);
  @override
  void visitEnumDeclaration(EnumDeclaration node) =>
      _owned(node.name.lexeme, OwnerKind.classLike, node);
  @override
  // ignore: experimental_member_use
  void visitExtensionTypeDeclaration(ExtensionTypeDeclaration node) =>
      _owned(node.name.lexeme, OwnerKind.classLike, node);
  @override
  void visitExtensionDeclaration(ExtensionDeclaration node) => _owned(
        node.name?.lexeme ?? '<ext@${node.offset}>',
        OwnerKind.extension,
        node,
      );

  @override
  void visitTopLevelVariableDeclaration(TopLevelVariableDeclaration node) {
    for (final v in node.variables.variables) {
      ix.topLevelNames.add(v.name.lexeme);
    }
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (node.parent is! CompilationUnit) return;
    ix.topLevelNames.add(node.name.lexeme);
    if (node.isGetter || node.isSetter) return;
    _fn(
      node.name.lexeme,
      node.functionExpression.parameters,
      node.functionExpression.body,
      false,
    );
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (node.isGetter || node.isSetter || node.isOperator || node.isAbstract)
      return;
    _fn(node.name.lexeme, node.parameters, node.body, node.isStatic);
  }

  void _fn(
    String name,
    FormalParameterList? pl,
    FunctionBody body,
    bool isStatic,
  ) {
    String? unsup;
    String text;
    if (body is BlockFunctionBody) {
      if (body.isAsynchronous || body.isGenerator) unsup = 'async/generator';
      final b = body.block;
      text = src.substring(b.leftBracket.end, b.rightBracket.offset);
    } else if (body is ExpressionFunctionBody) {
      if (body.isAsynchronous) unsup = 'async';
      text =
          'return ${src.substring(body.expression.offset, body.expression.end)};';
    } else {
      return;
    }
    final params = <ParamInfo>[];
    for (final p in pl?.parameters ?? const <FormalParameter>[]) {
      final inner = p is DefaultFormalParameter ? p.parameter : p;
      final n = inner.name?.lexeme;
      if (n == null ||
          inner is FieldFormalParameter ||
          inner is SuperFormalParameter) {
        unsup ??= 'field/super formal';
        continue;
      }
      params.add(
        ParamInfo(
          n,
          named: p.isNamed,
          required: p.isRequired,
          defaultText: p is DefaultFormalParameter && p.defaultValue != null
              ? src.substring(p.defaultValue!.offset, p.defaultValue!.end)
              : null,
        ),
      );
    }
    ix._add(
      FnDef(
        id: '$path#${_owner ?? ''}.$name',
        name: name,
        file: path,
        kind: _kind,
        owner: _owner,
        isStatic: isStatic,
        params: params,
        bodyText: text,
        unsupported: unsup,
      ),
    );
  }
}
