/// Extraction of pure-Dart public members from the saropa_dart_utils library
/// and the mutation operators used by `bin/inject_lib.dart` to re-implement
/// them as "project code".
///
/// Everything here is syntactic (parse only, no resolution) and deterministic
/// given a seeded [Random].
library;

import 'dart:io';
import 'dart:math';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

// ------------------------------------------------------------------ model

/// One parameter. [libName] is the name in the library signature (needed for
/// named-argument labels); [name] is the current local name in the project code.
class P {
  P(this.type, this.libName, this.kind, {this.def, String? name})
    : name = name ?? libName;

  final String type;
  final String libName;
  String name;
  final String kind; // req | opt | named | reqnamed
  final String? def;

  P copy({String? kind, bool dropDef = false}) => P(
    type,
    libName,
    kind ?? this.kind,
    def: dropDef ? null : def,
    name: name,
  );

  bool get isNamedKind => kind == 'named' || kind == 'reqnamed';
}

/// A library member that can be re-implemented standalone.
class LibMember {
  LibMember({
    required this.container,
    required this.kind,
    required this.name,
    required this.isGetter,
    required this.onType,
    required this.typeParams,
    required this.ret,
    required this.params,
    required this.bodySrc,
    required this.bodyIsExpr,
    required this.libRel,
    required this.line,
  });

  final String container; // extension / class name ('' for top-level)
  final String kind; // ext | static | top
  final String name;
  final bool isGetter;
  final String onType; // receiver type for ext members
  final String typeParams; // e.g. '<T>' (extension + member)
  final String ret;
  final List<P> params;
  final String bodySrc; // '=> expr;' or '{ ... }'
  final bool bodyIsExpr;
  final String
  libRel; // path under lib/, e.g. string/string_case_extensions.dart
  final int line;

  String get id =>
      container.isEmpty ? '$libRel#$name' : '$libRel#$container.$name';
  String get category =>
      libRel.contains('/') ? libRel.substring(0, libRel.indexOf('/')) : 'root';
  String get import => 'package:saropa_dart_utils/$libRel';
}

/// A project-side function under construction. [text] is authoritative.
class Fn {
  Fn(this.text, this.params, this.recv, this.member, {this.name = ''});

  String text;
  final List<P> params; // lib params with current local names
  String? recv; // current local name of the receiver parameter (ext members)
  final LibMember member;
  String name; // current function name

  Fn copy() =>
      Fn(text, [for (final p in params) p.copy()], recv, member, name: name);

  /// The call that replaces the duplicated implementation.
  String get expectedCall {
    final m = member;
    final args = <String>[];
    for (final p in m.params) {
      final cur = params.firstWhere((x) => x.libName == p.libName);
      args.add(p.isNamedKind ? '${p.libName}: ${cur.name}' : cur.name);
    }
    final a = args.join(', ');
    switch (m.kind) {
      case 'ext':
        return m.isGetter ? '$recv.${m.name}' : '$recv.${m.name}($a)';
      case 'static':
        return m.isGetter
            ? '${m.container}.${m.name}'
            : '${m.container}.${m.name}($a)';
      default:
        return m.isGetter ? m.name : '${m.name}($a)';
    }
  }
}

// ---------------------------------------------------------------- parsing

CompilationUnit? parse(String text) {
  final r = parseString(
    content: text,
    throwIfDiagnostics: false,
    featureSet: FeatureSet.latestLanguageVersion(),
  );
  return r.errors.isEmpty ? r.unit : null;
}

bool parsesClean(String t) => parse(t) != null;

FunctionDeclaration? parseFn(String text) {
  final u = parse(text);
  if (u == null) return null;
  for (final d in u.declarations) {
    if (d is FunctionDeclaration) return d;
  }
  return null;
}

class Edit {
  Edit(this.start, this.end, this.text);
  final int start, end;
  final String text;
}

String applyEdits(String s, List<Edit> edits) {
  edits.sort((a, b) => b.start.compareTo(a.start));
  var out = s;
  var lastStart = s.length + 1;
  for (final e in edits) {
    if (e.end > lastStart) continue;
    out = out.replaceRange(e.start, e.end, e.text);
    lastStart = e.start;
  }
  return out;
}

// ------------------------------------------------------------- sdk words

Set<String>? _coreWords;

/// Every identifier appearing in the Dart SDK core/collection/math/convert
/// sources: names in this set are treated as "probably core" members.
Set<String> coreWords() {
  if (_coreWords != null) return _coreWords!;
  final words = <String>{};
  final sdk = File(Platform.resolvedExecutable).parent.parent.path;
  final re = RegExp(r'[A-Za-z_]\w*');
  for (final lib in ['core', 'collection', 'math', 'convert', 'typed_data']) {
    final d = Directory('$sdk/lib/$lib');
    if (!d.existsSync()) continue;
    for (final f in d.listSync(recursive: true)) {
      if (f is File && f.path.endsWith('.dart')) {
        for (final m in re.allMatches(f.readAsStringSync())) {
          words.add(m.group(0)!);
        }
      }
    }
  }
  return _coreWords = words;
}

const Set<String> _typeLike = {
  'int',
  'double',
  'num',
  'bool',
  'dynamic',
  'void',
  'var',
  'final',
  'const',
  'late',
  'required',
  'print',
  'identical',
  'identityHashCode',
  'super',
  'this',
  'null',
  'true',
  'false',
  'is',
  'as',
  'in',
  'if',
  'else',
  'for',
  'while',
  'return',
  'throw',
  'new',
  'await',
  'async',
  'Function',
  'rethrow',
  'switch',
  'case',
  'default',
  'break',
  'continue',
  'try',
  'catch',
  'finally',
  'do',
  'assert',
  'covariant',
  'get',
  'set',
  'static',
  'extension',
  'on',
};

const Set<String> _globals = {
  'pi',
  'e',
  'utf8',
  'latin1',
  'json',
  'jsonEncode',
  'jsonDecode',
  'base64',
  'base64Encode',
  'base64Decode',
  'ascii',
  'ln2',
  'ln10',
  'sqrt2',
  'log2e',
  'unawaited',
  'debugPrint',
};

/// Core top-level functions that need `dart:math`.
const Set<String> _mathFns = {
  'min',
  'max',
  'pow',
  'sqrt',
  'sin',
  'cos',
  'tan',
  'atan',
  'atan2',
  'exp',
  'log',
  'acos',
  'asin',
};

// ------------------------------------------------------------- extraction

class _Collect extends RecursiveAstVisitor<void> {
  final Set<String> declared = {};
  final List<SimpleIdentifier> uses = [];
  int returns = 0;
  bool bad = false;

  @override
  void visitVariableDeclaration(VariableDeclaration n) {
    declared.add(n.name.lexeme);
    super.visitVariableDeclaration(n);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier n) {
    declared.add(n.name.lexeme);
    super.visitDeclaredIdentifier(n);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter n) {
    final nm = n.name;
    if (nm != null) declared.add(nm.lexeme);
    super.visitSimpleFormalParameter(n);
  }

  @override
  void visitFunctionTypedFormalParameter(FunctionTypedFormalParameter n) {
    declared.add(n.name.lexeme);
    super.visitFunctionTypedFormalParameter(n);
  }

  @override
  void visitFieldFormalParameter(FieldFormalParameter n) {
    bad = true;
  }

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement n) {
    declared.add(n.functionDeclaration.name.lexeme);
    super.visitFunctionDeclarationStatement(n);
  }

  @override
  void visitCatchClause(CatchClause n) {
    final e = n.exceptionParameter;
    if (e != null) declared.add(e.name.lexeme);
    final s = n.stackTraceParameter;
    if (s != null) declared.add(s.name.lexeme);
    super.visitCatchClause(n);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern n) {
    declared.add(n.name.lexeme);
    super.visitDeclaredVariablePattern(n);
  }

  @override
  void visitAwaitExpression(AwaitExpression n) {
    bad = true;
  }

  @override
  void visitYieldStatement(YieldStatement n) {
    bad = true;
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier n) {
    uses.add(n);
  }
}

/// True when [n] is a *reference* (not a declaration, label or member selector).
bool _isBareReference(SimpleIdentifier n) {
  final p = n.parent;
  if (n.inDeclarationContext()) return false;
  if (p is Label) return false;
  if (p is PropertyAccess && p.propertyName == n) return false;
  if (p is PrefixedIdentifier && p.identifier == n) return false;
  if (p is MethodInvocation &&
      p.methodName == n &&
      (p.target != null || p.isCascaded)) {
    return false;
  }
  if (p is ConstructorName || p is Annotation || p is NamedType) return false;
  if (p is ConstructorFieldInitializer) return false;
  if (p is SimpleFormalParameter || p is FunctionTypedFormalParameter)
    return false;
  return true;
}

class Extractor {
  Extractor(this.libDir) {
    denylist = _loadDeny();
  }

  final String libDir;
  late final Set<String> denylist;
  final Set<String> libNames = {};
  final List<LibMember> members = [];

  Set<String> _loadDeny() {
    final f = File(
      '${Platform.script.resolve('../src/lib_denylist.txt').toFilePath()}',
    );
    if (!f.existsSync()) return {};
    return {
      for (final l in f.readAsLinesSync())
        if (l.trim().isNotEmpty && !l.trim().startsWith('#'))
          l.trim().split(RegExp(r'\s+')).first,
    };
  }

  /// Pass 1 collects every public member name in the library; pass 2 extracts.
  void run() {
    final files =
        Directory(libDir)
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))
            .map((f) => f.path)
            .toList()
          ..sort();
    final parsed = <String, (String, CompilationUnit)>{};
    for (final path in files) {
      final src = File(path).readAsStringSync();
      final u = parse(src);
      if (u == null) continue;
      parsed[path] = (src, u);
      for (final d in u.declarations) {
        if (d is FunctionDeclaration) libNames.add(d.name.lexeme);
        if (d is ExtensionDeclaration) {
          for (final m in d.members) {
            if (m is MethodDeclaration) libNames.add(m.name.lexeme);
          }
        }
        if (d is ClassDeclaration) {
          for (final m in d.members) {
            if (m is MethodDeclaration) libNames.add(m.name.lexeme);
          }
        }
      }
    }
    final core = coreWords();
    libNames.removeWhere(core.contains);
    for (final path in files) {
      final e = parsed[path];
      if (e == null) continue;
      final rel = path.substring(libDir.length + 1).replaceAll('\\', '/');
      _file(rel, e.$1, e.$2);
    }
  }

  void _file(String rel, String src, CompilationUnit u) {
    if (rel.startsWith('flutter/') ||
        rel.startsWith('gesture/') ||
        rel.startsWith('color/')) {
      // directories that are Flutter-facing by design
      if (rel.startsWith('flutter/') || rel.startsWith('gesture/')) return;
    }
    final prefixes = <String>{};
    for (final d in u.directives) {
      if (d is ImportDirective) {
        final uri = d.uri.stringValue ?? '';
        if (uri.contains('flutter')) return; // not pure Dart
        final pfx = d.prefix?.name;
        if (pfx != null) prefixes.add(pfx);
      }
    }
    final fileNames = <String>{};
    for (final d in u.declarations) {
      if (d is FunctionDeclaration) fileNames.add(d.name.lexeme);
      if (d is TopLevelVariableDeclaration) {
        for (final v in d.variables.variables) {
          fileNames.add(v.name.lexeme);
        }
      }
    }
    for (final d in u.declarations) {
      if (d is FunctionDeclaration && !d.isGetter && !d.isSetter) {
        _member(
          rel,
          src,
          d.name,
          d.functionExpression.parameters,
          d.functionExpression.body,
          d.returnType,
          'top',
          '',
          '',
          d.functionExpression.typeParameters,
          null,
          false,
          prefixes,
          fileNames,
          d,
        );
      } else if (d is ExtensionDeclaration &&
          d.name != null &&
          d.onClause != null) {
        final on = d.onClause!.extendedType.toSource();
        final names = {
          ...fileNames,
          for (final m in d.members)
            if (m is MethodDeclaration) m.name.lexeme,
        };
        for (final m in d.members) {
          if (m is! MethodDeclaration || m.isOperator || m.isSetter) continue;
          _member(
            rel,
            src,
            m.name,
            m.parameters,
            m.body,
            m.returnType,
            m.isStatic ? 'static' : 'ext',
            d.name!.lexeme,
            on,
            m.typeParameters,
            d.typeParameters,
            m.isGetter,
            prefixes,
            names,
            m,
          );
        }
      } else if (d is ClassDeclaration) {
        final names = {
          ...fileNames,
          for (final m in d.members)
            if (m is MethodDeclaration) m.name.lexeme,
          for (final m in d.members)
            if (m is FieldDeclaration)
              for (final v in m.fields.variables) v.name.lexeme,
        };
        if (d.typeParameters != null) continue; // generic classes: skip
        for (final m in d.members) {
          if (m is! MethodDeclaration ||
              m.isOperator ||
              m.isSetter ||
              !m.isStatic)
            continue;
          _member(
            rel,
            src,
            m.name,
            m.parameters,
            m.body,
            m.returnType,
            'static',
            d.name.lexeme,
            '',
            m.typeParameters,
            null,
            m.isGetter,
            prefixes,
            names,
            m,
          );
        }
      }
    }
  }

  void _member(
    String rel,
    String src,
    Token nameTok,
    FormalParameterList? plist,
    FunctionBody body,
    TypeAnnotation? retT,
    String kind,
    String container,
    String onType,
    TypeParameterList? mtp,
    TypeParameterList? etp,
    bool isGetter,
    Set<String> prefixes,
    Set<String> siblingNames,
    AstNode node,
  ) {
    final name = nameTok.lexeme;
    if (name.startsWith('_')) return;
    if (retT == null) return;
    if (body is! ExpressionFunctionBody && body is! BlockFunctionBody) return;
    if (body is BlockFunctionBody && (body.isAsynchronous || body.isGenerator))
      return;
    if (body is ExpressionFunctionBody && body.isAsynchronous) return;
    // annotations that change meaning
    if (node is AnnotatedNode) {
      for (final a in node.metadata) {
        final n = a.name.name;
        if (n == 'override' || n == 'visibleForTesting' || n == 'protected')
          return;
      }
    }
    final bodySrc = src.substring(body.offset, body.end);
    if (bodySrc.length < 28 || bodySrc.length > 1100) return;
    if (bodySrc.contains('_') &&
        RegExp(r'(?<![A-Za-z0-9$])_[A-Za-z]').hasMatch(bodySrc))
      return;
    if (RegExp(r'\bk[A-Z]\w+').hasMatch(bodySrc)) return;
    if (RegExp(r'\bcharacters\b|\bCharacters\b').hasMatch(bodySrc)) return;
    if (RegExp(r'\bthis\.\w+\s*=[^=]').hasMatch(bodySrc))
      return; // mutates receiver

    // parameters
    final params = <P>[];
    if (plist != null) {
      for (final fp in plist.parameters) {
        var inner = fp;
        String? def;
        if (fp is DefaultFormalParameter) {
          inner = fp.parameter;
          def = fp.defaultValue?.toSource();
        }
        if (inner is! SimpleFormalParameter ||
            inner.type == null ||
            inner.name == null)
          return;
        final String k;
        if (fp.isRequiredPositional) {
          k = 'req';
        } else if (fp.isOptionalPositional) {
          k = 'opt';
        } else if (fp.isRequiredNamed) {
          k = 'reqnamed';
        } else {
          k = 'named';
        }
        params.add(P(inner.type!.toSource(), inner.name!.lexeme, k, def: def));
      }
    }
    final sig =
        '${retT.toSource()} ${params.map((p) => p.type).join(' ')} ${plist?.toSource()}';
    if (_unknownTypes(sig, mtp, etp)) return;
    if (params.any(
      (p) =>
          p.def != null &&
          RegExp(r'[A-Za-z]').hasMatch(p.def!) &&
          !RegExp(r"^(const |true|false|null|'|\x22|<|\[|\{)")
              .hasMatch(p.def!.trim()),
    )) {
      return;
    }

    // body analysis
    final wrapper = 'void _w() $bodySrc';
    final wu = parse(wrapper);
    if (wu == null) return;
    final fn = wu.declarations.first as FunctionDeclaration;
    final c = _Collect();
    fn.functionExpression.body.accept(c);
    if (c.bad) return;
    final declared = {...c.declared, for (final p in params) p.libName};
    final core = coreWords();
    final tpNames = {
      for (final t in [...?mtp?.typeParameters, ...?etp?.typeParameters])
        t.name.lexeme,
    };
    for (final n in c.uses) {
      final id = n.name;
      if (!_isBareReference(n)) {
        // member selector: must be core or a local; reject library-only names
        final p = n.parent;
        final selector =
            (p is PropertyAccess && p.propertyName == n) ||
            (p is PrefixedIdentifier && p.identifier == n) ||
            (p is MethodInvocation && p.methodName == n);
        if (selector && libNames.contains(id) && !core.contains(id)) return;
        if (selector && siblingNames.contains(id) && !core.contains(id)) return;
        continue;
      }
      if (declared.contains(id) || tpNames.contains(id)) continue;
      if (_typeLike.contains(id)) continue;
      if (prefixes.contains(id)) {
        return; // import prefixes need a matching import: skip such members
      }
      if (id[0].toUpperCase() == id[0] && id[0].toLowerCase() != id[0]) {
        if (!core.contains(id)) return; // unknown library type
        continue;
      }
      if (_mathFns.contains(id) || _globals.contains(id)) return;
      if (siblingNames.contains(id) && !core.contains(id) && kind != 'ext')
        return;
      if (kind != 'ext') {
        // bare lowercase reference in a static/top-level body that is not local: unknown
        if (!core.contains(id)) return;
      } else if (siblingNames.contains(id) && !core.contains(id)) {
        return; // implicit call of a sibling extension member
      }
    }
    if (c.returns > 99) return;

    final tp = [
      ...?etp?.typeParameters.map((t) => t.toSource()),
      ...?mtp?.typeParameters.map((t) => t.toSource()),
    ];
    final lm = LibMember(
      container: container,
      kind: kind,
      name: name,
      isGetter: isGetter,
      onType: onType,
      typeParams: tp.isEmpty ? '' : '<${tp.join(', ')}>',
      ret: retT.toSource(),
      params: params,
      bodySrc: bodySrc,
      bodyIsExpr: body is ExpressionFunctionBody,
      libRel: rel,
      line: '\n'.allMatches(src.substring(0, node.offset)).length + 1,
    );
    if (denylist.contains(lm.id)) return;
    members.add(lm);
  }

  bool _unknownTypes(String sig, TypeParameterList? a, TypeParameterList? b) {
    final tp = {
      for (final t in [...?a?.typeParameters, ...?b?.typeParameters])
        t.name.lexeme,
    };
    final core = coreWords();
    for (final m in RegExp(r'\b[A-Z]\w*').allMatches(sig)) {
      final w = m.group(0)!;
      if (tp.contains(w)) continue;
      if (!core.contains(w)) return true;
    }
    return false;
  }
}

// ---------------------------------------------------------- canonicalise

String _emitParams(List<P> ps) {
  final req = [
    for (final p in ps)
      if (p.kind == 'req') '${p.type} ${p.name}',
  ];
  final opt = [
    for (final p in ps)
      if (p.kind == 'opt')
        '${p.type} ${p.name}${p.def != null ? ' = ${p.def}' : ''}',
  ];
  final named = [
    for (final p in ps)
      if (p.kind == 'named')
        '${p.type} ${p.name}${p.def != null ? ' = ${p.def}' : ''}'
      else if (p.kind == 'reqnamed')
        'required ${p.type} ${p.name}',
  ];
  final parts = [...req];
  if (opt.isNotEmpty) parts.add('[${opt.join(', ')}]');
  if (named.isNotEmpty) parts.add('{${named.join(', ')}}');
  return parts.join(', ');
}

const _recvNames = <String, List<String>>{
  'String': ['text', 's', 'str'],
  'List': ['items', 'list', 'values'],
  'Iterable': ['items', 'seq', 'source'],
  'Map': ['map', 'table', 'dict'],
  'Set': ['set', 'bag', 'pool'],
  'DateTime': ['date', 'when', 'dt'],
  'Duration': ['span', 'elapsed', 'dur'],
  'int': ['n', 'count', 'number'],
  'double': ['x', 'amount', 'ratio'],
  'num': ['n', 'amount', 'value'],
};

/// Names usable as receiver (default pool, or the alternative pool).
String recvNameFor(LibMember m, Set<String> taken, {bool alt = false}) {
  final root = m.onType.replaceAll(RegExp(r'[<?].*'), '');
  final pool = _recvNames[root] ?? ['target', 'subject', 'obj'];
  final order = alt ? pool.reversed.toList() : pool;
  for (final n in order) {
    if (!taken.contains(n)) return n;
  }
  return '${order.first}_';
}

/// Builds the canonical project function for [m]: a top-level function that
/// takes the receiver as its first parameter. Returns null when the body
/// cannot be rewritten safely.
Fn? canonical(LibMember m, {String? fname}) {
  final wrapper = 'void _w(${_emitParams(m.params)}) ${m.bodySrc}';
  final u = parse(wrapper);
  if (u == null) return null;
  final fn = u.declarations.first as FunctionDeclaration;
  final body = fn.functionExpression.body;
  final c = _Collect();
  fn.functionExpression.parameters?.accept(c);
  body.accept(c);
  if (c.bad) return null;
  final declared = {...c.declared, for (final p in m.params) p.libName};
  final recv = m.kind == 'ext' ? recvNameFor(m, declared) : null;
  final core = coreWords();
  final edits = <Edit>[];
  final bodyStart = body.offset;
  if (m.kind == 'ext') {
    final tv = _ThisFinder();
    body.accept(tv);
    for (final t in tv.thises) {
      edits.add(Edit(t.offset - bodyStart, t.end - bodyStart, recv!));
    }
    for (final n in c.uses) {
      if (n.offset < body.offset || !_isBareReference(n)) continue;
      final id = n.name;
      if (declared.contains(id) || _typeLike.contains(id)) continue;
      final up = id[0].toUpperCase() == id[0] && id[0].toLowerCase() != id[0];
      if (up) continue;
      if (m.typeParams.contains(id)) continue;
      // implicit `this`
      final p = n.parent;
      final bare = p is InterpolationExpression && p.leftBracket.lexeme == r'$';
      edits.add(
        Edit(
          n.offset - bodyStart,
          n.end - bodyStart,
          bare ? '{$recv.$id}' : '$recv.$id',
        ),
      );
      if (!core.contains(id)) {
        // implicit use of a non-core name: treat as unsafe
        if (m.isGetter == false && !core.contains(id)) return null;
      }
    }
  }
  final newBody = applyEdits(m.bodySrc, edits);
  final params = [for (final p in m.params) p.copy()];
  final all = <P>[
    if (recv != null) P(m.onType, '', 'req', name: recv),
    ...params,
  ];
  final name = fname ?? m.name;
  final text = '${m.ret} $name${m.typeParams}(${_emitParams(all)}) $newBody\n';
  if (!parsesClean(text)) return null;
  return Fn(text, params, recv, m, name: name);
}

class _ThisFinder extends RecursiveAstVisitor<void> {
  final List<ThisExpression> thises = [];
  @override
  void visitThisExpression(ThisExpression n) => thises.add(n);
}

// ------------------------------------------------------------- operators

/// Pairs of source-level names for rename.
const _synonyms = <String, String>{
  'value': 'input',
  'text': 'content',
  'index': 'pos',
  'list': 'entries',
  'items': 'elements',
  'map': 'lookup',
  'start': 'from',
  'end': 'to',
  'count': 'total',
  'length': 'size',
  'separator': 'sep',
  'result': 'out',
  'i': 'k',
  'e': 'item',
  'a': 'lhs',
  'b': 'rhs',
  's': 'str',
  'str': 'line',
  'n': 'amount',
  'date': 'day',
  'other': 'rival',
  'key': 'k0',
  'values': 'vals',
  'element': 'entry',
  'pattern': 'rx',
  'prefix': 'head',
  'suffix': 'tail',
  'buffer': 'sb',
};

String _altName(String n, Set<String> taken) {
  var c = _synonyms[n] ?? 'my${n[0].toUpperCase()}${n.substring(1)}';
  while (taken.contains(c)) {
    c = '${c}_';
  }
  return c;
}

/// Renames the receiver, parameters and locals to different names.
Fn? renameAll(Fn f, Random rng) {
  final fd = parseFn(f.text);
  if (fd == null) return null;
  final c = _Collect();
  fd.functionExpression.parameters?.accept(c);
  fd.functionExpression.body.accept(c);
  final names = {...c.declared};
  if (names.isEmpty) return null;
  final taken = {...names, ...coreWords().where((w) => w.length < 3)};
  final map = <String, String>{};
  for (final n in names.toList()..sort()) {
    if (n.startsWith('_') && n.length == 1) continue;
    map[n] = _altName(n, taken);
    taken.add(map[n]!);
  }
  if (map.isEmpty) return null;
  final edits = <Edit>[];
  _declTokens(fd, (t) {
    final r = map[t.lexeme];
    if (r != null) edits.add(Edit(t.offset, t.end, r));
  });
  for (final n in c.uses) {
    if (n.inDeclarationContext()) continue;
    if (!_isBareReference(n)) {
      continue;
    }
    final r = map[n.name];
    if (r != null) edits.add(Edit(n.offset, n.end, r));
  }
  final out = applyEdits(f.text, edits);
  if (!parsesClean(out)) return null;
  final g = f.copy()..text = out;
  for (final p in g.params) {
    p.name = map[p.name] ?? p.name;
  }
  if (g.recv != null) g.recv = map[g.recv] ?? g.recv;
  return g;
}

/// Calls [cb] with every token that declares a name inside [fd].
void _declTokens(FunctionDeclaration fd, void Function(Token) cb) {
  final v = _DeclTokens(cb);
  fd.functionExpression.parameters?.accept(v);
  fd.functionExpression.body.accept(v);
}

class _DeclTokens extends RecursiveAstVisitor<void> {
  _DeclTokens(this.cb);
  final void Function(Token) cb;
  @override
  void visitVariableDeclaration(VariableDeclaration n) {
    cb(n.name);
    super.visitVariableDeclaration(n);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier n) {
    cb(n.name);
    super.visitDeclaredIdentifier(n);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter n) {
    if (n.name != null) cb(n.name!);
    super.visitSimpleFormalParameter(n);
  }

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement n) {
    cb(n.functionDeclaration.name);
    super.visitFunctionDeclarationStatement(n);
  }

  @override
  void visitCatchClause(CatchClause n) {
    if (n.exceptionParameter != null) cb(n.exceptionParameter!.name);
    if (n.stackTraceParameter != null) cb(n.stackTraceParameter!.name);
    super.visitCatchClause(n);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern n) {
    cb(n.name);
    super.visitDeclaredVariablePattern(n);
  }
}

List<String> _lexemes(String text) {
  final r = parseString(content: text, throwIfDiagnostics: false);
  final out = <String>[];
  for (Token? t = r.unit.beginToken; t != null && !t.isEof; t = t.next) {
    out.add(t.lexeme);
  }
  return out;
}

/// Re-lays-out the function: whitespace between tokens changes, tokens do not.
Fn? reformat(Fn f, Random rng) {
  final r = parseString(content: f.text, throwIfDiagnostics: false);
  final style = rng.nextInt(3); // 0 dense, 1 expanded, 2 mixed
  final indent = rng.nextBool() ? 2 : 4;
  final sb = StringBuffer();
  var depth = 0;
  Token? prev;
  for (Token? t = r.unit.beginToken; t != null && !t.isEof; t = t.next) {
    if (prev != null) {
      final adjacent = prev.end == t.offset;
      if (!adjacent) {
        final nl =
            prev.lexeme == ';' ||
            prev.lexeme == '{' ||
            t.lexeme == '}' && style != 0;
        if (nl && (style != 0 || prev.lexeme == '{')) {
          final d = t.lexeme == '}' ? depth - 1 : depth;
          sb.write('\n${' ' * (indent * (d < 0 ? 0 : d))}');
        } else if (style == 1 && rng.nextInt(6) == 0 && prev.lexeme != '=>') {
          sb.write('\n${' ' * (indent * (depth + 1))}');
        } else {
          sb.write(' ');
        }
      }
    }
    if (t.lexeme == '{' || t.lexeme == '(' && false) depth++;
    if (t.lexeme == '}') depth--;
    sb.write(t.lexeme);
    prev = t;
  }
  final out = '${sb.toString()}\n';
  if (out == f.text) return null;
  final a = _lexemes(f.text), b = _lexemes(out);
  if (a.length != b.length) return null;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return null;
  }
  return f.copy()..text = out;
}

const _phrases = [
  'normalise the input first',
  'handle the edge case',
  'compute the result',
  'NOTE: kept in sync with the web client',
  'TODO: revisit once the API settles',
  'fast path',
  'legacy behaviour, do not change',
  'see ticket 4812',
];

/// Adds line, block and doc comments without changing any token.
Fn? addComments(Fn f, Random rng) {
  final fd = parseFn(f.text);
  if (fd == null) return null;
  final body = fd.functionExpression.body;
  final edits = <Edit>[];
  if (body is BlockFunctionBody) {
    var k = 0;
    for (final s in body.block.statements) {
      if (k == 0 || rng.nextInt(3) != 0) {
        edits.add(
          Edit(
            s.offset,
            s.offset,
            '// ${_phrases[rng.nextInt(_phrases.length)]}\n  ',
          ),
        );
      }
      k++;
    }
    final last = body.block.statements.isEmpty
        ? null
        : body.block.statements.last;
    if (last != null) edits.add(Edit(last.end, last.end, ' // done'));
  } else if (body is ExpressionFunctionBody) {
    edits.add(
      Edit(
        body.expression.offset,
        body.expression.offset,
        '// ${_phrases[rng.nextInt(_phrases.length)]}\n    ',
      ),
    );
  }
  final start = fd.firstTokenAfterCommentAndMetadata.offset;
  edits.add(
    Edit(
      start,
      start,
      '/// ${_phrases[rng.nextInt(_phrases.length)]}.\n/* internal */ ',
    ),
  );
  final out = applyEdits(f.text, edits);
  if (!parsesClean(out)) return null;
  return f.copy()..text = out;
}

/// Renames the function and changes its parameter list: all parameters become
/// required positional, order reversed (when more than one).
Fn? wrapHelper(Fn f, Random rng, String newName) {
  final fd = parseFn(f.text);
  if (fd == null) return null;
  final all = <P>[
    if (f.recv != null) P(f.member.onType, '', 'req', name: f.recv),
    ...f.params,
  ];
  final newParams = [for (final p in all) p.copy(kind: 'req', dropDef: true)];
  if (newParams.length > 1) {
    newParams.shuffle(rng);
    if (_sameOrder(newParams, all)) {
      newParams
        ..clear()
        ..addAll(all.reversed.map((p) => p.copy(kind: 'req', dropDef: true)));
    }
  }
  final body = fd.functionExpression.body;
  final bodyText = f.text.substring(body.offset, body.end);
  final text =
      '${f.member.ret} $newName${f.member.typeParams}(${_emitParams(newParams)}) $bodyText\n';
  if (!parsesClean(text)) return null;
  final g = f.copy()
    ..text = text
    ..name = newName;
  for (final p in g.params) {
    p.name = newParams.firstWhere((q) => q.libName == p.libName).name;
  }
  return g;
}

bool _sameOrder(List<P> a, List<P> b) {
  for (var i = 0; i < a.length; i++) {
    if (a[i].libName != b[i].libName) return false;
  }
  return true;
}

// -- semantic mutations (expected: divergence) ----------------------------

class _Lits extends RecursiveAstVisitor<void> {
  final List<Literal> lits = [];
  @override
  void visitIntegerLiteral(IntegerLiteral n) => lits.add(n);
  @override
  void visitDoubleLiteral(DoubleLiteral n) => lits.add(n);
  @override
  void visitSimpleStringLiteral(SimpleStringLiteral n) => lits.add(n);
}

/// Changes one literal: 5 -> 6, 'ab' -> 'abX'. Never touches `0`/`1` when a
/// larger literal exists (those are usually structural).
Fn? changeLiteral(Fn f, Random rng) {
  final fd = parseFn(f.text);
  if (fd == null) return null;
  final v = _Lits();
  fd.functionExpression.body.accept(v);
  final cand = <Literal>[
    for (final l in v.lits)
      if (l is IntegerLiteral && (l.value ?? 0) > 1)
        l
      else if (l is DoubleLiteral && l.value != 0)
        l
      else if (l is SimpleStringLiteral &&
          l.value.isNotEmpty &&
          l.value.length < 40 &&
          l.parent is! InterpolationExpression)
        l,
  ];
  if (cand.isEmpty) return null;
  final l = cand[rng.nextInt(cand.length)];
  final String r;
  if (l is IntegerLiteral) {
    r = '${l.value! + 1}';
  } else if (l is DoubleLiteral) {
    r = '${l.value + 1}';
  } else {
    final s = l as SimpleStringLiteral;
    final src = f.text.substring(s.offset, s.end);
    final q = src.endsWith("'") ? "'" : '"';
    r = src.substring(0, src.length - q.length) + (s.isRaw ? '' : '') + 'X$q';
  }
  final out = applyEdits(f.text, [Edit(l.offset, l.end, r)]);
  if (!parsesClean(out)) return null;
  return f.copy()..text = out;
}

/// Removes the first early-return guard of a block body.
Fn? removeGuard(Fn f, Random rng) {
  final fd = parseFn(f.text);
  if (fd == null) return null;
  final body = fd.functionExpression.body;
  if (body is! BlockFunctionBody) return null;
  final st = body.block.statements;
  if (st.length < 2) return null;
  for (final s in st.take(st.length - 1)) {
    if (s is! IfStatement || s.elseStatement != null) continue;
    final t = s.thenStatement;
    final isRet =
        t is ReturnStatement ||
        t is ExpressionStatement && t.expression is ThrowExpression ||
        t is Block &&
            t.statements.isNotEmpty &&
            t.statements.last is ReturnStatement;
    if (!isRet) continue;
    final cond = s.expression.toSource();
    if (cond.contains('null') || cond.contains(' is ')) continue; // promotion
    final out = applyEdits(f.text, [Edit(s.offset, s.end, '')]);
    if (!parsesClean(out)) continue;
    return f.copy()..text = out;
  }
  return null;
}

// -- semantics-preserving structural mutations -----------------------------

/// Swaps two adjacent independent local declarations.
Fn? reorderIndependent(Fn f, Random rng) {
  final fd = parseFn(f.text);
  if (fd == null) return null;
  final body = fd.functionExpression.body;
  if (body is! BlockFunctionBody) return null;
  final st = body.block.statements;
  final pairs = <int>[];
  for (var i = 0; i + 1 < st.length - 1; i++) {
    final a = st[i], b = st[i + 1];
    if (a is! VariableDeclarationStatement ||
        b is! VariableDeclarationStatement)
      continue;
    final da = {for (final v in a.variables.variables) v.name.lexeme};
    final db = {for (final v in b.variables.variables) v.name.lexeme};
    final ua = _idents(a), ub = _idents(b);
    if (da.intersection(ub).isNotEmpty || db.intersection(ua).isNotEmpty)
      continue;
    if (da.intersection(db).isNotEmpty) continue;
    pairs.add(i);
  }
  if (pairs.isEmpty) return null;
  final i = pairs[rng.nextInt(pairs.length)];
  final a = st[i], b = st[i + 1];
  final ta = f.text.substring(a.offset, a.end),
      tb = f.text.substring(b.offset, b.end);
  final sep = f.text.substring(a.end, b.offset);
  final out = applyEdits(f.text, [Edit(a.offset, b.end, '$tb$sep$ta')]);
  if (!parsesClean(out)) return null;
  return f.copy()..text = out;
}

Set<String> _idents(AstNode n) {
  final v = _Collect();
  n.accept(v);
  return {for (final u in v.uses) u.name};
}

class _Ret extends RecursiveAstVisitor<void> {
  int count = 0;
  @override
  void visitReturnStatement(ReturnStatement n) => count++;
  @override
  void visitFunctionExpression(FunctionExpression n) {} // returns in lambdas
  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement n) {}
}

/// loop <-> fold / collection-for / ternary <-> if idiom rewrite (Type-4).
Fn? idiomVariant(Fn f, Random rng) {
  final fd = parseFn(f.text);
  if (fd == null) return null;
  final body = fd.functionExpression.body;
  final head = f.text.substring(0, body.offset);
  Expression? expr;
  if (body is ExpressionFunctionBody) {
    expr = body.expression;
  } else if (body is BlockFunctionBody) {
    final st = body.block.statements;
    if (st.length == 1 && st.first is ReturnStatement) {
      expr = (st.first as ReturnStatement).expression;
    }
    // block [for (x in X) { if (c) return B; } return !B;] -> any / every
    if (st.length == 2 && st[0] is ForStatement && st[1] is ReturnStatement) {
      final fs = st[0] as ForStatement;
      final parts = fs.forLoopParts;
      final r2 = (st[1] as ReturnStatement).expression;
      if (parts is ForEachPartsWithDeclaration && r2 is BooleanLiteral) {
        Statement b = fs.body;
        if (b is Block && b.statements.length == 1) b = b.statements.first;
        if (b is IfStatement && b.elseStatement == null) {
          Statement t = b.thenStatement;
          if (t is Block && t.statements.length == 1) t = t.statements.first;
          if (t is ReturnStatement && t.expression is BooleanLiteral) {
            final tv = (t.expression as BooleanLiteral).value;
            if (tv != r2.value) {
              final cond = b.expression.toSource();
              final it = parts.iterable.toSource();
              final p = parts.loopVariable.name.lexeme;
              final call = tv
                  ? '($it).any(($p) => $cond)'
                  : '($it).every(($p) => !($cond))';
              final out = '$head=> $call;\n';
              if (parsesClean(out)) return f.copy()..text = out;
            }
          }
        }
      }
    }
    // block [if (c) return a; return b;] -> ternary
    if (st.length == 2 && st[0] is IfStatement && st[1] is ReturnStatement) {
      final i = st[0] as IfStatement;
      var t = i.thenStatement;
      if (t is Block && t.statements.length == 1) t = t.statements.first;
      final r2 = (st[1] as ReturnStatement).expression;
      if (i.elseStatement == null &&
          t is ReturnStatement &&
          t.expression != null &&
          r2 != null) {
        final out =
            '$head=> ${i.expression.toSource()} ? ${t.expression!.toSource()} : ${r2.toSource()};\n';
        if (parsesClean(out)) return f.copy()..text = out;
      }
    }
  }
  if (expr == null) return null;
  // ternary -> if/return
  if (expr is ConditionalExpression) {
    final out =
        '$head{\n  if (${expr.condition.toSource()}) {\n    return ${expr.thenExpression.toSource()};\n  }\n  return ${expr.elseExpression.toSource()};\n}\n';
    if (parsesClean(out)) return f.copy()..text = out;
  }
  // X.any / every / where / map -> loop or fold
  if (expr is MethodInvocation &&
      expr.target != null &&
      expr.argumentList.arguments.length == 1) {
    final a = expr.argumentList.arguments.first;
    final x = expr.target!.toSource();
    final m = expr.methodName.name;
    if (a is FunctionExpression &&
        a.parameters?.parameters.length == 1 &&
        a.body is ExpressionFunctionBody) {
      final p = a.parameters!.parameters.first.name!.lexeme;
      final pe = (a.body as ExpressionFunctionBody).expression.toSource();
      String? out;
      final useLoop = rng.nextBool();
      if (m == 'any') {
        out = useLoop
            ? '$head{\n  for (final $p in $x) {\n    if ($pe) {\n      return true;\n    }\n  }\n  return false;\n}\n'
            : '$head=> $x.fold<bool>(false, (acc, $p) => acc || ($pe));\n';
      } else if (m == 'every') {
        out = useLoop
            ? '$head{\n  for (final $p in $x) {\n    if (!($pe)) {\n      return false;\n    }\n  }\n  return true;\n}\n'
            : '$head=> $x.fold<bool>(true, (acc, $p) => acc && ($pe));\n';
      }
      if (out != null && parsesClean(out)) return f.copy()..text = out;
    }
  }
  if (expr is MethodInvocation &&
      expr.methodName.name == 'toList' &&
      expr.target is MethodInvocation) {
    final inner = expr.target as MethodInvocation;
    if (inner.target != null && inner.argumentList.arguments.length == 1) {
      final a = inner.argumentList.arguments.first;
      if (a is FunctionExpression &&
          a.parameters?.parameters.length == 1 &&
          a.body is ExpressionFunctionBody) {
        final p = a.parameters!.parameters.first.name!.lexeme;
        final pe = (a.body as ExpressionFunctionBody).expression.toSource();
        final x = inner.target!.toSource();
        String? out;
        if (inner.methodName.name == 'where') {
          out = '$head=> [for (final $p in $x) if ($pe) $p];\n';
        } else if (inner.methodName.name == 'map') {
          out = '$head=> [for (final $p in $x) $pe];\n';
        }
        if (out != null && parsesClean(out)) return f.copy()..text = out;
      }
    }
  }
  return null;
}

// -- inline at a call site -------------------------------------------------

/// Inlines the function body into a bigger host function. Returns the host
/// text, the expected-call expression and the 0-based host line range of the
/// inlined fragment, or null when the body cannot be inlined.
({String text, String call, int startLine, int endLine, String hostName})?
inlineSite(Fn f, Random rng, String hostName) {
  final fd = parseFn(f.text);
  if (fd == null) return null;
  final body = fd.functionExpression.body;
  final voidRet = f.member.ret == 'void';
  String? stmts;
  String? resultExpr;
  if (body is ExpressionFunctionBody) {
    if (voidRet) return null;
    resultExpr = body.expression.toSource();
  } else if (body is BlockFunctionBody) {
    final st = body.block.statements;
    final rv = _Ret();
    body.block.accept(rv);
    if (voidRet) {
      if (rv.count != 0) return null;
      stmts = f.text.substring(st.first.offset, st.last.end);
    } else {
      if (st.isEmpty || st.last is! ReturnStatement || rv.count != 1)
        return null;
      final r = (st.last as ReturnStatement).expression;
      if (r == null) return null;
      resultExpr = r.toSource();
      if (st.length > 1)
        stmts = f.text.substring(st.first.offset, st[st.length - 2].end);
    }
  } else {
    return null;
  }
  // host params: receiver + member params as required positional
  final all = <P>[
    if (f.recv != null) P(f.member.onType, '', 'req', name: f.recv),
    ...f.params.map((p) => p.copy(kind: 'req', dropDef: true)),
  ];
  final lines = <String>[];
  lines.add(
    '  final ctxTag_${rng.nextInt(90) + 10} = DateTime(2024, ${1 + rng.nextInt(12)}, ${1 + rng.nextInt(27)});',
  );
  lines.add('  final audit = <String>[];');
  lines.add("  audit.add('begin');");
  final startIdx = lines.length;
  final callFn = f.copy()..name = f.name;
  final call = callFn.expectedCall;
  if (stmts != null) lines.addAll(stmts.split('\n').map((l) => '  $l'));
  if (!voidRet) {
    lines.add('  final inlinedResult = ${resultExpr!};');
  }
  final endIdx = lines.length - 1;
  lines.add("  audit.add('end');");
  lines.add(
    voidRet
        ? '  return audit.length;'
        : '  return \'\${audit.length}:\$inlinedResult\';',
  );
  final ret = voidRet ? 'int' : 'String';
  final text =
      '$ret $hostName${f.member.typeParams}(${_emitParams(all)}) {\n${lines.join('\n')}\n}\n';
  if (!parsesClean(text)) return null;
  // 0-based line index of the first inlined line is 1 (header) + startIdx
  return (
    text: text,
    call: voidRet ? '$call;' : call,
    startLine: 1 + startIdx,
    endLine: 1 + endIdx,
    hostName: hostName,
  );
}

// ---------------------------------------------------------------- decoys

/// Placeholder returned value for a return type, or null when unknown.
String? defaultFor(String ret) {
  final r = ret.trim();
  if (r.endsWith('?')) return 'null';
  if (r == 'void') return null;
  if (r == 'String') return "'n/a'";
  if (r == 'bool') return 'false';
  if (r == 'int') return '-1';
  if (r == 'double') return '0.5';
  if (r == 'num') return '-1';
  if (r == 'DateTime') return 'DateTime(1999)';
  if (r == 'Duration') return 'Duration.zero';
  if (r.startsWith('List<') || r.startsWith('Iterable<')) return '<Never>[]';
  if (r.startsWith('Set<')) return '<Never>{}';
  if (r.startsWith('Map<')) return '<Never, Never>{}';
  return null;
}

const _flips = <String, String>{
  '&&': '||',
  '||': '&&',
  '<=': '>=',
  '>=': '<=',
  '==': '!=',
  '!=': '==',
};

const _nameFlips = <String, String>{
  'isEmpty': 'isNotEmpty',
  'isNotEmpty': 'isEmpty',
  'first': 'last',
  'last': 'first',
  'trimLeft': 'trimRight',
  'trimRight': 'trimLeft',
  'toLowerCase': 'toUpperCase',
  'toUpperCase': 'toLowerCase',
  'startsWith': 'endsWith',
  'endsWith': 'startsWith',
  'indexOf': 'lastIndexOf',
  'lastIndexOf': 'indexOf',
  'any': 'every',
  'every': 'any',
  'skip': 'take',
  'take': 'skip',
  'floor': 'ceil',
  'ceil': 'floor',
  'isBefore': 'isAfter',
  'isAfter': 'isBefore',
};

/// Applies [count] semantic flips (operators / method names) to a function.
Fn? flipSemantics(Fn f, Random rng, int count) {
  final fd = parseFn(f.text);
  if (fd == null) return null;
  final edits = <Edit>[];
  final cands = <Edit>[];
  final v = _Flip(
    cands,
    f.text,
    nullSafe: f.text.contains('null') || f.text.contains('?'),
  );
  fd.functionExpression.body.accept(v);
  if (cands.length < count) return null;
  cands.shuffle(rng);
  edits.addAll(cands.take(count));
  final out = applyEdits(f.text, edits);
  if (out == f.text || !parsesClean(out)) return null;
  return f.copy()..text = out;
}

class _Flip extends RecursiveAstVisitor<void> {
  _Flip(this.out, this.src, {required this.nullSafe});
  final List<Edit> out;
  final String src;

  /// Logical / equality flips can break null promotion, so skip them then.
  final bool nullSafe;
  @override
  void visitBinaryExpression(BinaryExpression n) {
    final r = _flips[n.operator.lexeme];
    final logical = const {'&&', '||', '==', '!='}.contains(n.operator.lexeme);
    if (r != null && !(nullSafe && logical))
      out.add(Edit(n.operator.offset, n.operator.end, r));
    super.visitBinaryExpression(n);
  }

  void _name(SimpleIdentifier n) {
    final r = _nameFlips[n.name];
    if (r != null) out.add(Edit(n.offset, n.end, r));
  }

  @override
  void visitMethodInvocation(MethodInvocation n) {
    if (n.target != null) _name(n.methodName);
    super.visitMethodInvocation(n);
  }

  @override
  void visitPropertyAccess(PropertyAccess n) {
    _name(n.propertyName);
    super.visitPropertyAccess(n);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier n) {
    _name(n.identifier);
    super.visitPrefixedIdentifier(n);
  }
}
