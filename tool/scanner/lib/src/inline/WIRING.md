# inline/ wiring notes

Barrel: `package:saropa_scan/src/inline/inline.dart`. Nothing outside `inline/`, `test/inline/` and
`tool/inline_probe.dart` was edited. Design and measurements: `plans/scanner/unified/06_inlining_outlining_composition.md`.

## Entry points
- `FnIndex(label)..addSource(path, source)..finish()`: parses (no resolution), blanks comments, extracts
  top-level functions and methods (class, mixin, enum, extension, extension type), builds the syntactic call
  graph, Tarjan SCCs (`recursive`, `scc`), `callersMap()`. `resolver` is the hook for a resolved mode
  (`FnDef? Function(MethodInvocation, FnDef)`), consulted before name resolution.
- `Expander(index, maxDepth: 2, budgetTokens: 800).expand(fn, depth)` -> `Expansion{text, inlined, caveats,
  refused, budgetHit}`. `expandOnly(fn, {ids})` = partial level.
- `levelHashes(expander, fn)` -> `List<LevelHash>` (level 0, 1, 2, single-callee partials; duplicates dropped).
- `InlineMatcher(projectIndex, libIndex).matchAll()` -> `InlineMatch` (kind: libraryInlined / projectInlined /
  both / direct, evidence string "matches X after inlining ...", caveats).
- `CompositionFinder(matcher).find(fn, level: 0|1)` -> `Composition` (windows, coverage, fidelity, proposal,
  chained flag, notes) or null.
- Probe: `dart run tool/inline_probe.dart <project> <libdir> [--depth= --budget= --min-tokens= --compose]`.

## Local substitutes (replace when the shared APIs land)
- Hash: `InlineHasher` interface, default `NormalizerHasher` = `normalize/normalizeSource` tokens, SHA-1,
  literals kept RAW (the stock `exactHash` abstracts most literals and collides `'x'`/`'y'`). Swap for the
  unified alpha-invariant hash by implementing `hash(canonicalText)`; input is always `void f(p..) { body }`.
- Library side: `FnIndex` over `lib/` stands in for `UtilIndex` (libmatch/ did not exist when written).
  A `UtilIndex` adapter only has to produce `FnDef`s (id, owner kind, params, statement-body text).
- Resolution is syntactic. `Resolved.how` is `scope | static | unique-name | resolved`; `unique-name`
  matches add a caveat `resolved by unique name only`, which caps assurance at REVIEW in plan 04 terms.

## Integration contract with plan 04 (assurance ladder)
`Expander` is the L1 "splice body at call site" step: `_instantiate` (argument substitution, fresh locals
`_i<N>_x`, temps for impure/assigned args) and the hoist rule are reusable for round-trip proofs. Caveats
(`evaluation order assumed`, `unique name`) must be mapped to `LayerResult.cap = review`.
