# Wiring the metrics engine

Import `package:saropa_scan/src/metrics/metrics.dart`. Nothing here touches cli/scan/config/match/clones.

## Per file (scan.dart, runs inside the existing worker isolates)

```dart
final fm = analyzeMetrics(file: relPath, source: content, config: cfg.metrics,
    recordPoints: wantsDupes);               // FileMetrics: plain data, isolate-sendable
findings.addAll(metricsFindings(fm, cfg.metrics));   // kind metric:<name>, ruleId metrics.<name>
```

- Skip generated files / `exclude:` globs as for other rules. Cost: one `parseString` per file; if another rule
  already parsed the file, reuse that unit by moving the `_Collector` call (it only needs `CompilationUnit` + `LineInfo`).
- Cache: findings are per-file; include `cfg.metrics.cacheKey` in the cache key (it contains `kMetricsVersion`,
  `halstead`, `flatSwitchWeight`, `cyclomaticExtended`). Thresholds only affect `metricsFindings`, so they can be
  applied after the cache if `FileMetrics` (`toJson()/fromJson`) is cached instead of findings.

## Config (config.dart) - `saropa_scan.yaml`

```yaml
metrics:
  enabled: true
  cyclomatic: 15            # number = warning bound (info scaled ~2/3); or {info: 10, warning: 15}; or off
  cognitive: {info: 15, warning: 25}
  nesting: 5
  loc: 100
  statements: off
  params: 5
  returns: 8
  build_size: 100
  god_class: {fields: 15, methods: 20}
  halstead: false           # true = collect; halstead_volume: {warning: 1500} also enables it
  flat_switch_weight: 0.2
  cyclomatic_extended: false
  exclude_names: [copyWith]
```

Parse with `MetricsConfig.fromMap(yamlMap['metrics'])` (YamlMap is a Map); show `cfg.warnings` to the user.
Add `metrics.*` ruleIds/`metric:*` kinds to severities/ignore handling; findings use `info|warning` only.
Suggested CLI: `--metrics` (or `scan --only metrics`), `--metrics-top N` printing `MetricsIndex.top(N)`.

## Clone ranking (clones/)

```dart
final index = MetricsIndex(allFileMetrics);       // build once after the scan phase
final c = index.complexityOf(occ.file, occ.range); // BlockComplexity
roi = c.weight * (occurrences - 1);               // weight = cyclomatic + cognitive
```

`complexityOf` returns the function's numbers for a whole-function range, otherwise sums the decision points inside
the range (cognitive nesting stays relative to the enclosing function). Unknown file/range gives `weight == 1`.
File keys must match the `file` passed to `analyzeMetrics` (use the same scan-root-relative `/` paths).

## Definitions

- Cyclomatic: saropa_lints `avoid_high_cyclomatic_complexity` (closures skipped, flat switch 0.2/case, `??` counts).
- Cognitive (Sonar-style): if/for/while/do/switch/catch/`?:` = +1 + nesting; else-if/else +1; `&&`/`||`/`??` +1 per
  operator sequence; `?.`, `!`, `??=`, cascades, async/await = 0; collection if/for = like statements; switch
  expression +1 (arms free); lambdas/local functions nest +1 and fold into the parent; labeled break/continue +1;
  direct recursion +1; pattern `||`/`&&` +1.
- Nesting: Block depth inside the body (body block = 0), closures reset (saropa_lints `avoid_deep_nesting`).
- LOC: code lines of the body (blank/comment-only lines excluded). Statements: all non-Block statements incl. closures.
- Limits: field initialisers and top-level variable initialisers (closures there) are not measured; constructors
  initialiser lists are. Brace-less `if` bodies do not add Block depth.
