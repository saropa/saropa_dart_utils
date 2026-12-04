/// Syntactic signature index of the util package: lets the verifier type
/// template holes from the REAL signature of the replacement member (extension
/// `on` type, parameter types) instead of guessing. Uses the analyzer's parser
/// only (no resolution, no Flutter needed).
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:path/path.dart' as p;

import '../package_private.dart';

/// One declared parameter.
class SigParam {
  const SigParam(
    this.name,
    this.type, {
    this.named = false,
    this.required = false,
  });
  final String name;
  final String type;
  final bool named;
  final bool required;
}

/// A member found in a util library.
class SigMember {
  SigMember({
    required this.name,
    required this.owner,
    required this.onType,
    required this.isStatic,
    required this.isGetter,
    required this.params,
    required this.returnType,
    required this.typeVars,
    required this.start,
    required this.end,
    required this.file,
  });

  final String name;

  /// Extension/class name, or empty for a top-level function.
  final String owner;

  /// Extension `on` type source; null for top-level/static/class members.
  final String? onType;
  final bool isStatic;
  final bool isGetter;
  final List<SigParam> params;
  final String returnType;

  /// type variable -> bound source ('' when unbounded); extension + method level.
  final Map<String, String> typeVars;

  /// Offsets of the whole member declaration (incl. doc comment) in [file].
  final int start;
  final int end;
  final String file;
}

/// Lazily parses util files and answers member lookups.
class SigIndex {
  SigIndex(this.repoRoot, this.pkgName);

  final String repoRoot;
  final String pkgName;
  final Map<String, List<SigMember>> _byFile = <String, List<SigMember>>{};

  /// typedef name -> (type parameter names, aliased type source).
  final Map<String, ({List<String> params, String body})> typedefs =
      <String, ({List<String> params, String body})>{};
  Map<String, Set<String>>? _declared;

  /// Files under `lib/` declaring a member/function named [name].
  Set<String> filesDeclaring(String name) {
    if (_declared == null) {
      final Map<String, Set<String>> d = <String, Set<String>>{};
      final Directory lib = Directory(p.join(repoRoot, 'lib'));
      if (lib.existsSync()) {
        for (final FileSystemEntity f in lib.listSync(
          recursive: true,
          followLinks: false,
        )) {
          if (f is File && f.path.endsWith('.dart')) {
            // Parsed even when private, because parsing also collects typedefs.
            final List<SigMember> members = membersOf(f.path);
            // These files become import suggestions, so lib/src is left out.
            if (isPackagePrivate(p.relative(f.path, from: lib.path))) continue;
            for (final SigMember m in members) {
              d.putIfAbsent(m.name, () => <String>{}).add(f.path);
            }
          }
        }
      }
      _declared = d;
    }
    return _declared![name] ?? <String>{};
  }

  /// Absolute path of a `package:<pkgName>/...` URI, or null.
  String? pathOf(String uri) {
    final String pre = 'package:$pkgName/';
    if (!uri.startsWith(pre)) return null;
    return p.join(repoRoot, 'lib', uri.substring(pre.length));
  }

  List<SigMember> membersOf(String path) => _byFile.putIfAbsent(path, () {
        try {
          final File f = File(path);
          if (!f.existsSync()) return <SigMember>[];
          return _parse(path, f.readAsStringSync());
        } on Object {
          return <SigMember>[];
        }
      });

  /// Members named [name] declared in the library at [importUri] (and the
  /// libraries it re-exports). [owner] narrows to a class/extension name.
  List<SigMember> lookup(String importUri, String name, {String? owner}) {
    final String? path = pathOf(importUri);
    if (path == null) return <SigMember>[];
    final List<SigMember> out = <SigMember>[];
    final Set<String> seen = <String>{};
    void visit(String path, int depth) {
      if (!seen.add(path) || depth > 3) return;
      for (final SigMember m in membersOf(path)) {
        if (m.name == name && (owner == null || m.owner == owner)) out.add(m);
      }
      final File f = File(path);
      if (!f.existsSync()) return;
      for (final RegExpMatch m in RegExp(
        r'''^\s*export\s+['"]([^'"]+)['"]''',
        multiLine: true,
      ).allMatches(f.readAsStringSync())) {
        final String d = m.group(1)!;
        final String? ep = d.startsWith('package:')
            ? pathOf(d)
            : (d.contains(':')
                ? null
                : p.normalize(p.join(p.dirname(path), d)));
        if (ep != null) visit(ep, depth + 1);
      }
    }

    visit(path, 0);
    return out;
  }

  List<SigMember> _parse(String path, String src) {
    final unit = parseString(content: src, throwIfDiagnostics: false).unit;
    final List<SigMember> out = <SigMember>[];
    // `part` files belong to this library: their members are indexed under it.
    for (final Directive d in unit.directives) {
      if (d is PartDirective) {
        final String? uri = d.uri.stringValue;
        if (uri == null || uri.contains(':')) continue;
        final File pf = File(p.normalize(p.join(p.dirname(path), uri)));
        if (pf.existsSync()) out.addAll(_parse(pf.path, pf.readAsStringSync()));
      }
    }
    for (final CompilationUnitMember d in unit.declarations) {
      if (d is GenericTypeAlias) {
        typedefs[d.name.lexeme] = (
          params: <String>[
            for (final TypeParameter t
                in d.typeParameters?.typeParameters ?? <TypeParameter>[])
              t.name.lexeme,
          ],
          body: d.type.toSource(),
        );
      } else if (d is FunctionTypeAlias) {
        final String ps = d.parameters.parameters
            .map((FormalParameter fp) => fp.toSource())
            .join(', ');
        typedefs[d.name.lexeme] = (
          params: <String>[
            for (final TypeParameter t
                in d.typeParameters?.typeParameters ?? <TypeParameter>[])
              t.name.lexeme,
          ],
          body: '${d.returnType?.toSource() ?? 'dynamic'} Function($ps)',
        );
      }
    }
    Map<String, String> tvars(TypeParameterList? l) => <String, String>{
          if (l != null)
            for (final TypeParameter t in l.typeParameters)
              t.name.lexeme: t.bound?.toSource() ?? '',
        };
    String ptype(FormalParameter fp) {
      FormalParameter q = fp;
      if (q is DefaultFormalParameter) q = q.parameter;
      if (q is SimpleFormalParameter) return q.type?.toSource() ?? 'dynamic';
      if (q is FunctionTypedFormalParameter) {
        final String ret = q.returnType?.toSource() ?? 'dynamic';
        final String ps = q.parameters.parameters.map(ptype).join(', ');
        return '$ret Function($ps)${q.question != null ? '?' : ''}';
      }
      return 'dynamic';
    }

    List<SigParam> params(FormalParameterList? l) => <SigParam>[
          if (l != null)
            for (final FormalParameter fp in l.parameters)
              SigParam(
                fp.name?.lexeme ?? '_',
                ptype(fp),
                named: fp.isNamed,
                required: fp.isRequired,
              ),
        ];
    void add({
      required String name,
      required String owner,
      String? onType,
      required bool isStatic,
      required bool isGetter,
      required FormalParameterList? ps,
      required String ret,
      required Map<String, String> tv,
      required AstNode node,
    }) {
      final int start = node is AnnotatedNode
          ? (node.firstTokenAfterCommentAndMetadata.offset)
          : node.offset;
      final int docStart = node is AnnotatedNode ? node.offset : node.offset;
      out.add(
        SigMember(
          name: name,
          owner: owner,
          onType: onType,
          isStatic: isStatic,
          isGetter: isGetter,
          params: params(ps),
          returnType: ret,
          typeVars: tv,
          start: docStart < start ? docStart : start,
          end: node.end,
          file: path,
        ),
      );
    }

    for (final CompilationUnitMember d in unit.declarations) {
      if (d is FunctionDeclaration) {
        add(
          name: d.name.lexeme,
          owner: '',
          isStatic: true,
          isGetter: d.isGetter,
          ps: d.functionExpression.parameters,
          ret: d.returnType?.toSource() ?? 'dynamic',
          tv: tvars(d.functionExpression.typeParameters),
          node: d,
        );
      } else if (d is ExtensionDeclaration) {
        final String on = d.onClause?.extendedType.toSource() ?? '';
        final Map<String, String> etv = tvars(d.typeParameters);
        for (final ClassMember m in d.members) {
          if (m is MethodDeclaration) {
            add(
              name: m.name.lexeme,
              owner: d.name?.lexeme ?? '',
              onType: m.isStatic ? null : on,
              isStatic: m.isStatic,
              isGetter: m.isGetter,
              ps: m.parameters,
              ret: m.returnType?.toSource() ?? 'dynamic',
              tv: <String, String>{...etv, ...tvars(m.typeParameters)},
              node: m,
            );
          }
        }
      } else if (d is ClassDeclaration ||
          d is MixinDeclaration ||
          d is EnumDeclaration) {
        final String cname = (d as NamedCompilationUnitMember).name.lexeme;
        final List<ClassMember> members = switch (d) {
          ClassDeclaration c => c.members,
          MixinDeclaration m => m.members,
          EnumDeclaration e => e.members,
          _ => <ClassMember>[],
        };
        for (final ClassMember m in members) {
          if (m is MethodDeclaration) {
            add(
              name: m.name.lexeme,
              owner: cname,
              isStatic: m.isStatic,
              isGetter: m.isGetter,
              ps: m.parameters,
              ret: m.returnType?.toSource() ?? 'dynamic',
              tv: tvars(m.typeParameters),
              node: m,
            );
          }
        }
      }
    }
    return out;
  }
}
