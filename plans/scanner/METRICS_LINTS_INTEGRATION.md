# Metrics: saropa_lints integration decision

Reference read-only: `saropa_lints` (`lib/src/rules/code_quality/complexity_rules.dart`,
`architecture/structure_rules.dart`, `architecture/architecture_rules.dart`).

## What saropa_lints offers today

| Rule id | Measures | Threshold (hard-coded `static const`) | Severity |
| --- | --- | --- | --- |
| `avoid_high_cyclomatic_complexity` | 1 + if/for(+for-in)/while/do/switch case/catch/`?:`/`&&`/`\|\|`/`??`; closures NOT descended; `copyWith` skipped; flat switch (every case one trivial stmt, no guard) = 1 + 0.2 per case; truncated to int | > 15 | warning |
| `avoid_deep_nesting` | count of `Block` ancestors inside one function body (body block = 0; closures reset) | > 5 (fires once at depth 6) | warning |
| `avoid_long_functions` | code lines (non-blank, non-comment tokens' lines) of the body | > 100 | info |
| `avoid_long_parameter_list` | all params; skipped when none is required, and for `copyWith` | > 5 | info |
| `avoid_god_class` | fields (not static const/final) vs methods (no getters/setters) | > 15 fields or > 20 methods | warning |
| `avoid_complex_conditions` / `avoid_excessive_expressions` | operators per expression | 3 / 5 | - |
| file length family | code lines per file | 200/300/500/1000... | - |

No cognitive complexity, return count, Halstead or build-size metric. No per-rule numeric config: thresholds are
compile-time constants; users can only enable/disable or change severity in `analysis_options.yaml`
(`saropa_lints: rules:`). The violation export (`reports/.saropa_lints/violations.json`, schema 1.0) carries
`file,line,rule,message,severity,impact` only - it reports a violation, **never the metric value**, and only values over
the threshold, written when the analyzer plugin has run.

## Options

- (a) Reuse the export: needs saropa_lints installed + a full analyzer run first; stale file; no values for functions
  below threshold, so the clone ranker cannot ask "how complex is this block"; no cognitive. Rejected as the source.
- (b) Reimplement natively: works standalone, one `parseString` pass per file (no resolution), isolate-friendly,
  gives raw numbers for ranking. Risk: numbers drift from saropa_lints.
- (c) Both with consistent thresholds.

## Recommendation: (b) native, with (c)-style alignment (no runtime dependency)

1. Native engine is the only source of numbers (`lib/src/metrics/`). The scanner must run without saropa_lints and stay
   fast on huge projects; reading someone else's export cannot give per-function values or a block index.
2. Definitions are pinned to saropa_lints where it defines them, so a user running both sees the same verdict:
   - `metrics.cyclomatic` replicates the counter above exactly (incl. closure skipping, `copyWith` skip, flat-switch 0.2,
     truncation). Extra constructs (switch-expression arms, collection if/for) are opt-in (`cyclomatic_extended`).
   - `metrics.nesting` = Block-ancestor depth, same reset at closures; default warning > 5.
   - `metrics.loc` = code lines of the body (not the whole declaration); default warning > 100.
   - `metrics.params`: same "all optional => skip" exemption; default > 5. `metrics.godClass`: same field/method
     counting rules, > 15 / > 20.
   - Metrics saropa_lints lacks (cognitive, returns, statements, build size, Halstead) use documented defaults.
3. Names: native ruleIds are `metrics.<name>`, kind `metric:<name>`; `saropa_lints_rule` mapping lives in
   `kSaropaLintsRuleFor` (e.g. `metrics.cyclomatic` -> `avoid_high_cyclomatic_complexity`) so reports can show
   "also reported by saropa_lints as ...".
4. Optional later enrichment (not required): if `violations.json` exists, a consistency check can warn when a
   function over our threshold is absent from the export (version skew). Never a hard dependency.
5. Severity: only `info`/`warning` exist in Finding; each metric has `info` and `warning` bounds (value > bound).
   Defaults put `warning` at saropa_lints' threshold and `info` at ~2/3 of it.
6. Config (`metrics:` in saropa_scan.yaml), all optional: `enabled`, per-metric number (= warning bound) or
   `{info:, warning:}` or `off`, `flat_switch_weight`, `cyclomatic_extended`, `halstead`, `exclude_names`.

## Open points for the owner

- If saropa_lints ever exposes thresholds in config, read them from `analysis_options.yaml` as defaults.
- Cognitive complexity default (info 15 / warning 25) follows Sonar's 15 baseline; adjust after dogfooding.
