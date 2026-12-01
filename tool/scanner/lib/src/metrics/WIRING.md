# Complexity weight (internal)

`lib/src/metrics/` is no longer a findings engine. Complexity, nesting, long function, long parameter list and
god class findings come from saropa_lints (`avoid_high_cyclomatic_complexity`, `avoid_deep_nesting`,
`avoid_long_functions`, `avoid_long_parameter_list`, `avoid_god_class`); see
`plans/scanner/METRICS_LINTS_INTEGRATION.md`. What remains is a per-block number the lints export does not carry:
cyclomatic complexity and code lines, used to rank clone clusters.

Public surface (`package:saropa_scan/src/metrics/metrics.dart`): `analyzeMetrics`, `FileMetrics`, `FunctionMetrics`,
`MetricsIndex`, `BlockComplexity`. No config key, no `metrics.*` ruleIds, no thresholds.

## Wiring (already done, in `clones/clone_runner.dart`)

`CloneRunner.run(...)` and `detectClusters(...)` take `bool complexityWeight = true`. After
`CloneDetector.detect`, `applyComplexityWeight`:

1. parses (once) only the files that hold a cluster member (`analyzeMetrics`, source from the `FileUnit`);
2. prices each member with `MetricsIndex.complexityOf(file, range)`; `weight = 1 + log2(cyclomatic)` (>= 1);
3. multiplies the cluster ROI score (`occurrences * avgTokens * distinctFiles`) by the mean member weight;
4. re-sorts (stable) and renumbers ids `clone-001..`, so ids always follow the final rank.

`complexityOf` returns the function's numbers for a whole-function range, otherwise sums the decision points inside
the range. Unknown file/range gives weight 1.

## Opt-out flag (owned by the DupesCommand agent)

Pass `complexityWeight: !args['no-complexity-weight']` from `DupesCommand` (`runner_adapters.dart`) into
`CloneRunner.run`. With `false` the plain detector score and ids are untouched (`test/metrics/metrics_test.dart`
asserts both).

## Definition

Cyclomatic follows saropa_lints `avoid_high_cyclomatic_complexity`: `if`/else-if/`for`/`while`/`do`/`catch`/`?:`,
`&&`/`||`/`??` +1 each, non-flat switch +1 per non-default case, flat dispatch switch 1 + 0.2 per case, closures and
collection `if`/`for` not counted. LOC = lines with at least one token of the body (blank/comment-only excluded).
Bump `kMetricsVersion` when this changes.
