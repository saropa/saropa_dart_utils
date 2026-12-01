# Clone core wiring (CLI side)

Everything below is already implemented in `lib/src/clones/`; `cli.dart` /
`dupes_command.dart` only need to parse flags and pass them through. All new
`CloneRunner` parameters are optional; omitting them keeps the historical
behaviour (minStatements 6, minOccurrences 3, similarity 0.85, no preset).

## Building the option set

```dart
var o = preset == null ? CloneOptions.legacy(minStatements: ..., minOccurrences: ..., similarity: ...)
                       : CloneOptions.preset(preset);        // strict|balanced|loose|exploratory
o = o.copyWith(                                              // only the flags the user passed
  similarity: s, minTokens: t, maxGap: g, ignoreLiterals: true,
  ignoreIdentifiers: .., ignoreTypes: .., callOrderSignificant: .., crossFileOnly: ..,
  includeTests: .., excludeBoilerplate: .., minStatements: .., minOccurrences: ..,
  explainRatio: .., minInterest: ..);
await CloneRunner(jobs: j).run(root: r, options: o, graphPath: '.saropa_scan/clone_graph.json',
                               registryPath: '.saropa_scan/clone_ids.json', ...existing args);
```
`options` supersedes `minStatements/minOccurrences/similarity` when given.
`o.describe()` gives the UI label ("balanced +2").

## Flags

| Flag | Maps to |
|---|---|
| `--preset strict\|balanced\|loose\|exploratory` | `CloneOptions.preset(name)` |
| `--similarity 0.80` | `copyWith(similarity:)` (token-LCS ratio; size-adjusted by `S_eff(n)`) |
| `--min-tokens N` | `copyWith(minTokens:)` (fuzzy matches below N tokens ignored) |
| `--max-gap N` | `copyWith(maxGap:)` (longest contiguous inserted/deleted token run) |
| `--ignore-literals` | `copyWith(ignoreLiterals: true)` (default on except `strict`) |
| `--ignore-identifiers`, `--cross-file-only`, `--include-tests`, `--no-boilerplate-filter`, `--call-order-insensitive` | same-named `copyWith` fields |
| `--sweep 0.6:0.95:0.05` | `runner.sweep(root:, from:, to:, step:, options:, graphPath:)` then print `formatSweep(rows)`. Reads the persisted graph (no rescan) when its floor <= `from`; otherwise scans once at floor `from` and saves it. |
| `--explain-pair a.dart:12 b.dart:40` | `await runner.explainPair(root:, a:, b:, options:)` -> `PairExplanation?` (`null` = no block at that line); print `.toText()` (header is `87% (~4 edits)`; `.summary()` is the one-liner; `.bySetting` says what `--ignore-literals` etc. would give) |
| `--show-nested` | `runner.lastAll` instead of the returned roots (children carry `parent`, ids like `clone-001.1`) |

## Output fields available on every `CloneCluster`

`stableId` (`c_xxxxxxxx`, survives edits via medoid-hash + member-overlap
matching against the registry file; use instead of the rank id `clone-001`
for suppressions/baselines), `rawScore` (old size-only score), `score`
(`rawScore * (0.5 + interest)`), `interest` 0..1, `medoidIndex`,
`minSimilarity`/`meanSimilarity`, `memberSimilarity[i]`/`memberEdits[i]`,
`similarityLabel` ("87% (~4 edits)"), `independent` + `container`,
`children` and `childBlocks` (explained clusters; link these in a finding's
`related`), `parent`.

For `finding_builder.dart` (not edited here): `related` should append
`c.childBlocks` locations (or `children` ids) after the sibling members, add
`'stableId': c.stableId`, `'independent': c.independent`,
`'similarityLabel': c.similarityLabel` to the `cluster` map.

## Semantics worth knowing

* Reporting is single-level: `detectClusters` returns only roots; a cluster is
  hidden when >= `explainRatio` (0.8) of its members lie inside another
  cluster's members and `occ <= occ(parent)*(1+explainSlack 0.25)`. A cluster
  with MORE occurrences than its container is kept and flagged `independent`.
* Statement runs are found by seeding on 2 consecutive statements, extending
  both ways with <= `maxStmtGap` skipped statements per side (maximal clone),
  then verified by banded token LCS. `emitWindows` is off in the runner
  (sliding windows are no longer needed).
* Clustering is leader/medoid (members directly similar to the medoid, no
  chaining); fuzzy clusters are capped at 60 members, exact ones are not.
* The persisted graph is keyed by file-content digest + build knobs
  (`minStatements`, abstraction, `minTokens`, ...). Threshold, `maxGap`
  (up to 40 stored), `includeTests`, `crossFileOnly`, `minOccurrences`,
  `minInterest` can change without a rescan; lowering `minStatements` or
  `minTokens`, or raising abstraction, needs one.


## Noise filters (on by default)

Implemented in `lib/src/clones/noise/`, driven by `CloneOptions` fields; the
detector applies them (file filters before the graph is built, cluster filters
before subsumption). `CloneDetector.lastNoise` is a `NoiseStats` (per-reason
counts and examples; `describe()` / `toJson()`).

| Flag | `copyWith` |
|---|---|
| `--no-noise-filter` | `noiseFilters: false` (master switch; raw engine) |
| `--include-generated` | `excludeGenerated: false` (headers, `.g/.freezed/.pb/.gr/.mocks.dart`, l10n, FFI/JNI bindings) |
| `--low-priority normal` | `excludeLowPriority: false` (test/example/fixtures/test_data/website i18n paths) |
| `--include-data-tables` | `excludeDataTables: false`, `--data-literal-ratio 0.6` -> `dataLiteralRatio` |
| `--include-declarative` | `excludeDeclarative: false`, `--declarative-ratio`, `--declarative-min-statements 15` |
| `--min-expression-tokens 60` | `minExpressionTokens` |
| `--huge-cluster 25:40` | `hugeClusterMembers`, `hugeClusterMaxTokens` |
| `--single-file-min-tokens 100` | `singleFileMinTokens` (0 = allow small single-file clusters) |
| `--why-filtered` | print `runner.stats.noise.describe()` (see below) |

`CloneRunStats` (clone_runner.dart, not edited here) needs one field:
`NoiseStats noise = NoiseStats();` (import `noise/noise_stats.dart`) and
`stats.noise = detector.lastNoise;` next to `..clusters = clusters.length;`.
Also wrap `suggestUtil` calls defensively if desired (it now catches itself).
`CloneDetector()` built WITHOUT options keeps the raw engine (filters off) so
`tests_delta/dup_tests.dart` is unchanged.
