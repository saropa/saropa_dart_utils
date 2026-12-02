/// Canonicalisation layer (CL0..CL2 implemented, CL3/CL4 documented stubs).
///
/// Sits between parser and hasher: [canonicalizeMember] turns one function /
/// method / constructor AST into a canonical token list (original offsets are
/// kept for reporting; the source is never rewritten). Adapters live in
/// `normalize/normalize.dart` (`NormalizeOptions.canon`) and
/// `clones/block_normalizer.dart` (`CanonBlockNormalizer`).
///
/// Safety: every rule is tagged R (replacement-safe) or D (detection only).
/// A result is replaceable only when [CanonResult.dMask] is 0; callers must
/// offer a "replace with shared helper" only then, else "similar, verify".
library;

import 'package:analyzer/dart/ast/ast.dart';

import 'canon_level.dart';
import 'convert.dart';
import 'engine.dart';
import 'ir.dart';
import 'printer.dart';
import 'rules.dart';
import 'types.dart';

export 'canon_level.dart';
export 'ir.dart' show PTok, N, kIdent, kInt, kDouble, kStr, kPunct;
export 'rules.dart' show Rule, RuleClass, canonRules, deferredRules;
export 'convert.dart' show MemberInfo, Ty;
export 'types.dart' show TypeMode, TypeEnv;

/// Options for [canonicalizeMember].
class CanonOptions {
  const CanonOptions({
    this.level = CanonLevel.cl1,
    this.typeMode = TypeMode.declared,
    this.extensions = const <String, Set<String>>{},
    this.resolver,
    this.includeMetadata = false,
    this.keepReturnType = false,
    this.rules,
  });

  final CanonLevel level;
  final TypeMode typeMode;

  /// Extra extension name -> member names (e.g. the util library extensions).
  final Map<String, Set<String>> extensions;
  final String? Function(int off, int end)? resolver;

  /// Keep `@annotations` in the stream (normalizeSource does, clones do not).
  final bool includeMetadata;

  /// Keep return types in the stream (clone normalizer convention).
  final bool keepReturnType;

  /// Override the rule list / order (property tests).
  final List<Rule>? rules;
}

/// Canonical form of one member.
class CanonResult {
  CanonResult(
    this.toks,
    this.spans,
    this.tree,
    this.fired,
    this.dMask,
    this.capHits,
    this.fireCounts,
    this.locals,
  );

  final List<PTok> toks;

  /// Statement token ranges `[start, end)` into [toks].
  final List<(int, int)> spans;
  final N tree;

  /// Bit per rule id fired anywhere in the member.
  final int fired;

  /// Subset of [fired] that fired in detection-only (D) mode.
  final int dMask;
  final int capHits;
  final Map<int, int> fireCounts;

  /// Names declared as locals / parameters in the member.
  final Set<String> locals;

  /// True when no D rule fired (replacement guarantee may rely on it).
  bool get replaceable => dMask == 0;

  /// Names of fired rules.
  List<String> get firedNames => <String>[
        for (final r in canonRules)
          if (fired & r.bit != 0) r.name,
      ];
}

final Expando<Map<String, Set<String>>> _extCache =
    Expando<Map<String, Set<String>>>('ext');

Map<String, Set<String>> _fileExtensions(AstNode member) {
  final root = member.root;
  if (root is! CompilationUnit) return const <String, Set<String>>{};
  return _extCache[root] ??= <String, Set<String>>{
    for (final d in root.declarations)
      if (d is ExtensionDeclaration && d.name != null)
        d.name!.lexeme: <String>{
          for (final m in d.members)
            if (m is MethodDeclaration) m.name.lexeme,
        },
  };
}

/// Converts [member] to the IR (no rewriting).
(N, TypeEnv, MemberInfo) buildTree(AstNode member, CanonOptions o) {
  final info = collectInfo(member);
  final tree = Converter(
    info,
    includeMetadata: o.includeMetadata,
    keepReturnType: o.keepReturnType,
  ).convMember(member);
  final ext = <String, Set<String>>{
    ..._fileExtensions(member),
    ...o.extensions,
  };
  final env = TypeEnv(
    mode: o.typeMode,
    declTypes: info.declTypes,
    extensions: ext,
    resolver: o.resolver,
  );
  return (tree, env, info);
}

/// Rewrites an already built tree (exposed for idempotence tests).
N rewriteTree(N tree, TypeEnv env, CanonOptions o, {CanonEngine? engine}) =>
    (engine ?? CanonEngine(level: o.level, rules: o.rules)).run(tree, env);

/// Canonicalises one member. At [CanonLevel.cl0] the tree is still built and
/// printed but no rule fires; callers needing byte-identical CL0 output use
/// the legacy token paths instead (the adapters do).
CanonResult canonicalizeMember(
  AstNode member, {
  CanonOptions options = const CanonOptions(),
}) {
  final (tree, env, info) = buildTree(member, options);
  final engine = CanonEngine(level: options.level, rules: options.rules);
  final out = engine.run(tree, env);
  final printed = printTree(out);
  return CanonResult(
    printed.toks,
    printed.spans,
    out,
    out.fired,
    out.dMask,
    engine.capHits,
    engine.fireCounts,
    info.locals,
  );
}

/// Hash-stable text of a canonical member (token lexemes joined by space).
String canonText(CanonResult r) => r.toks.map((t) => t.lex).join(' ');
