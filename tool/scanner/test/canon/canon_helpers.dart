import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:saropa_scan/src/canon/canon.dart';
import 'package:saropa_scan/src/clones/block_normalizer.dart';
import 'package:saropa_scan/src/clones/hashing.dart';

/// All members (functions / methods / constructors) of [src].
List<AstNode> membersOf(String src) {
  final u = parseString(content: src, throwIfDiagnostics: false).unit;
  final out = <AstNode>[];
  for (final d in u.declarations) {
    if (d is FunctionDeclaration) out.add(d);
    if (d is ClassDeclaration) {
      for (final m in d.members) {
        if (m is MethodDeclaration || m is ConstructorDeclaration) out.add(m);
      }
    }
  }
  return out;
}

/// Exact hash of the first member of [src] through the clone pipeline at [level].
String hashAt(String src, CanonLevel level, {bool struct = false}) {
  final fn = membersOf(src).first;
  final toks = blockNormalizerFor(level).normalize(fn);
  final h = hashSlice(toks, 0, toks.length);
  return struct ? h.struct : h.exact;
}

CanonResult canonOf(
  String src,
  CanonLevel level, {
  TypeMode types = TypeMode.declared,
}) =>
    canonicalizeMember(
      membersOf(src).first,
      options: CanonOptions(level: level, typeMode: types),
    );

String text(String src, CanonLevel level) => canonText(canonOf(src, level));
