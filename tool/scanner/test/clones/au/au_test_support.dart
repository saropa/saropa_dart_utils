import 'package:analyzer/dart/ast/ast.dart';
import 'package:saropa_scan/src/clones/au/au.dart';

/// Initializer expression of `var x = <src>;`.
Expression ex(String src) {
  final u = parseAu('var x = $src;');
  return (u.declarations.first as TopLevelVariableDeclaration)
      .variables
      .variables
      .first
      .initializer!;
}

/// Body block of `void f() { <src> }`.
Block blk(String src) {
  final u = parseAu('void f() {\n$src\n}');
  return ((u.declarations.first as FunctionDeclaration).functionExpression.body
          as BlockFunctionBody)
      .block;
}

/// All top-level declarations (functions / classes) of [src].
List<CompilationUnitMember> decls(String src) => parseAu(src).declarations;

/// Every top-level function of [src] (or method of the classes in order).
List<AstNode> fns(String src) {
  final out = <AstNode>[];
  for (final d in parseAu(src).declarations) {
    if (d is FunctionDeclaration) out.add(d);
    if (d is ClassDeclaration) {
      out.addAll(d.members.whereType<MethodDeclaration>());
    }
  }
  return out;
}

String dump(FunctionProposal p) {
  final b = StringBuffer()
    ..writeln(
      'tier=${p.tier.name} refusals=${p.refusals.map((r) => r.code.name).toList()}',
    )
    ..writeln('${p.signature} ${p.body}');
  for (final s in p.params) {
    b.writeln('  param ${s.declaration} role=${s.role.name} args=${s.args}');
  }
  for (final c in p.callSites) {
    b.writeln('  call[${c.occurrence}] ${c.text}');
  }
  b.writeln('cost=${p.cost?.toJson()} notes=${p.notes}');
  return b.toString();
}
