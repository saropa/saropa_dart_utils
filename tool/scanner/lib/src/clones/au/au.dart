/// AST-level anti-unification (barrel).
///
/// Stable API:
///  * `unify(a, b, [AuOptions])` / `unifyMany(nodes, [AuOptions])` -> [AuResult]
///    (template with holes, per-occurrence bindings with source ranges + text,
///    hole kinds, alpha-renaming of region-bound variables).
///  * `matchPattern(pattern, target, vars)` one-way matching that binds a util's
///    parameters to project expressions (library matching).
///  * `proposeFunction(nodes, ...)` / `proposeFromResult(result, ...)` ->
///    [FunctionProposal]: name, signature (positional / named / optional /
///    defaults / generics / callbacks / records), body, per-occurrence call-site
///    rewrites, budget check, cost/benefit score and data-valued refusals.
///  * `proposeForCluster(cluster, files)` adapter for token-level clone clusters.
///  * `parseAu(source)` parses with positions retained and registers the text.
library;

export 'au_types.dart';
export 'cluster_adapter.dart'
    show
        AuOccurrence,
        AuParseCache,
        parseOccurrence,
        proposalToSuggestion,
        proposeForCluster;
export 'proposal_types.dart';
export 'proposer.dart' show proposeFromResult, proposeFunction;
export 'source.dart' show AstNodeLike, locOf, normText, parseAu, sourceOf;
export 'unifier.dart' show matchPattern, unify, unifyMany;
