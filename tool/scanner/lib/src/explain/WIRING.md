# explain/ wiring (owners of cli.dart / scan.dart / config.dart apply this)

All engines are read-only replays; none is invoked during a normal scan.

| Command | Call | Needs from other owners |
|---|---|---|
| `explain F:L` | `explainAt(src, rel, L, catalog, severities:, ignoreRules:, minConfidence:)` then `.render()` / JSON | pass the same config values scan used |
| `why-not RULE F:L` | `nearestMiss(unit, entry, CompiledPattern.compile(entry.pattern)!, L)`; no rule id -> `closestRules(unit, catalog, L)` | none |
| `explain-cluster ID` | `alignTokens(unitA.tokens.sublist(a.tokStart,a.tokEnd), ...)` per block pair vs. the first block; `.explainSimilarity()`, `.inferredHoles` | cluster ids must be stable across runs (hash of member exactHashes); clones/ to expose `FileUnit.tokens` |
| `doctor` | `mergeWithProvenance(layers)`; `excludingGlob(path, globs, matcher)` | config.dart to return each layer with source file:line, and its glob matcher |
| `--trace` | write `runLogLine(...)` to `.saropa_scan/run.log` | scan.dart emits phase events (see 14_explainability.md) |
Register `export 'src/explain/explain.dart';` in lib/saropa_scan.dart.
