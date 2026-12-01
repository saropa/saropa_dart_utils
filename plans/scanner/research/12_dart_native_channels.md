# 12 Dart-native distribution channels (research + experiments)

Env: Dart 3.9.4, scratch copy of `tool/scanner` (analyzer 7.7.1). Scratch: `$SCRATCH/pkg_dist`
(`.../scratchpad/pkg_dist`). dart.dev was unreachable from the sandbox; format facts below come from the
Flutter data-driven-fixes doc (raw.githubusercontent) and the SDK `data_driven_fixes.md`.

## 1. `dart fix` data-driven fixes (`lib/fix_data.yaml`)
Mechanism: a package ships `lib/fix_data.yaml` (`version: 1`, `transforms:` of `{title, date, element,
changes}`); the consumer's analyzer finds it through package_config when a file imports that package, and
`dart fix --apply` / IDE quick fixes run it. No scanner needed.
Change kinds: `rename`, `renameParameter`, `addParameter`, `removeParameter`, `changeParameterType`
(non-null only), `addTypeParameter`, `replacedBy` (element or whole library). Element kinds: class, constant,
constructor, enum, extension, field, function, getter, method, mixin, setter, typedef, variable; members use
`inClass/inEnum/inExtension/inMixin`. Conditions only `&&`, `==`, `!=`. Official audience: Flutter packages.
Limits that matter to us: element-to-element only (no expression/pattern rewrite), `replacedBy` limited to
constructors/functions/static/getters/setters, cannot add an import for a different library, the new element
must share `uris`, no package-version range (applies to whatever the user imports).

Scan of `lib/` (`grep @Deprecated`): **2 members**, both `StringNullableExtensions` getters
(`isNullOrEmpty`, `isNotNullOrEmpty`, string_nullable_extensions.dart). **0 of 2 map cleanly**: the stated
replacement is `x == null || x.isEmpty` (an expression that must be inlined at the call site; promotes `x`).
Proposal written to `$SCRATCH/fix_data.proposal.yaml`: `transforms: []` plus a commented rename template
(not placed in repo; an empty/odd file is useless, adding it is only worthwhile after the first real rename).
Gaps: (a) expression inlining, (b) the whole 1395-entry catalog (414 matchable rules) is idiom -> util
ADOPTION (`s[0].toUpperCase()+s.substring(1)` -> `s.capitalize()`); there is no old element, so
fix_data cannot carry any of it, (c) cross-package targets (collection/intl packs) are not ours to ship.
Verdict: fix_data is the right channel for FUTURE API churn of saropa_dart_utils itself (rename/move/
replace a member, deprecate-and-forward). Policy: every deprecation that has a 1:1 element successor must
land with a fix_data transform in the same PR (CI check: `@Deprecated` count == transforms covered or an
allowlist note). Adoption rules need the scanner or a plugin.

## 2. Analyzer plugins (`analysis_server_plugin`)
saropa_lints (read-only): `lib/main.dart` exports top-level `final plugin = SaropaLintsPlugin()` (extends
`Plugin`, `start()` loads config, `register()` -> `registerSaropaLintRules`); fixes subclass
`SaropaFixProducer extends ResolvedCorrectionProducer` registered with `registerFixForRule`; consumers add
`plugins: saropa_lints: ^x` to analysis_options.yaml. pubspec pins `analysis_server_plugin ^0.3.15`
with `analyzer ">=13 <15"` and SDK `>=3.11`; it states each plugin release pins ONE analyzer version, so
the plugin must track SDK/analyzer churn (it carries a compat layer `analyzer_compat.dart`). Our scanner
uses analyzer ^7 and SDK >=3.5 - the two cannot live in one package without version split.
Feasibility for catalog replacements as native lints: 414 token/AST rules -> one generic `AnalysisRule`
that loads the embedded catalog, matches in a visitor, reports with the util name, plus ONE generic
`ResolvedCorrectionProducer` applying `replacement` + import (the scanner already has match + fix code in
`lib/src/match`, `lib/src/fix`, so cost is mostly an adapter, est. 1-2 weeks incl. compat testing, then
ongoing analyzer-bump tax). Benefits: squiggles + quick fix + `dart analyze` + CI for free, no exe. Limits:
per-file/per-unit only (no cross-file clone clusters, no repo-level dupes report, no cache/baseline of our
own), IDE issue cap, plugin runs in a separate isolate (startup cost, memory), analyzer-version lock,
needs consumer analysis_options edit, single-file type facts only (our `TypeVerifier` verification step has
to run via the plugin's resolved unit, which is fine). Recommendation: phase 2 thin plugin = catalog
rules only; clusters/dupes stay in CLI. Do not start before catalog format is frozen.

## 3. Machine output compatibility
- `dart analyze --format=machine` (pipe-separated `SEVERITY|TYPE|CODE|file|line|col|len|message`) and
  `--format=json` exist; cheap to EMIT (one-line mapper from Finding); useful for editors/CI problem
  matchers. Ingest is not needed.
- SARIF 2.1.0: emit (GitHub code scanning, VS Code SARIF viewer). Map rule id -> `ruleId`, util
  replacement -> `fixes[].artifactChanges[].replacements`, confidence -> `properties`, level from safety tier;
  clone clusters -> `relatedLocations` / `codeFlows`. Medium effort (~150 lines), high value. Priority 1.
- DCM: no stable public schema we verified; treat as out of scope except via SARIF (DCM can export code-
  climate/JSON but ingest adds nothing).
- saropa_lints export (`reports/.saropa_lints/violations.json`, schema "1.0", read from
  VIOLATION_EXPORT_API.md): root `{schema, version, timestamp, sessionId, config, summary, violations[]}`,
  violation `{file(rel, fwd slash), line(1-based), rule, message, correction?, severity error|warning|info,
  impact, priority, owasp}`. EMIT-compatible subset is easy (we have file/line/rule/message/severity); we
  lack `impact/owasp` so use a distinct `schema` string (`saropa_scan/1`) and the same field names so the
  Log Capture consumer can read both; INGEST: optional `--merge-lints violations.json` to rank our dupes
  next to lint hot spots by file (read-only, tolerate missing fields, check `schema == "1.0"`).

## 4. pub.dev presence and the catalog-lookup RISK
pubspec has `executables: saropa_scan:` (`publish_to: none` today). `dart pub publish --dry-run` on a
copy: `assets/` IS included (archive 193 KB); only warnings are LICENSE, homepage/repository, `docs/` ->
`doc/` rename (not blockers for design). Publish also requires a non-`none` publish_to and OK analyzer
dependency story (analyzer ^7 vs consumers' SDK; global activation resolves its own tree, isolated).
EXPERIMENTS (cwd = scratch `elsewhere/`, catalog = 1395 entries when found):
| # | run | result |
|---|-----|--------|
| 1 | `dart <abs>/bin/saropa_scan.dart catalog --list` (JIT, other cwd) | OK 1395 |
| 2 | `dart pub global activate --source path` then `saropa_scan catalog --list` from other cwd | OK 1395 (resolves into the SOURCE dir; shim runs `dart pub global run`, re-resolves each start, noisy "Resolving dependencies" on stderr) |
| 3 | `dart run saropa_scan ...` in package | OK 1395 |
| 4 | `dart compile exe` (27.8 s, 9.5 MB), run from other cwd | **FAIL SILENT: 0 entries, exit 0**, looks in `<exe dir>/../assets/catalog` |
| 5 | same exe copied elsewhere | same 0 entries (`<dir>/../assets/catalog`) |
| 6 | same exe + `SAROPA_SCAN_CATALOG=<dir>` | OK 1395 (env override works) |
| 7 | `dart compile aot-snapshot` + `dartaotruntime` | FAIL silent, 0 entries |
Cause: in AOT, `Isolate.resolvePackageUri` returns null (no package_config), so code falls to
`Platform.script`-relative path. Hosted `global activate` (copy into pub-cache) is expected to behave like #2
because package_config is present (could not test hosted without a registry; dry-run confirms assets ship).
Worse than a crash: a missing catalog yields an EMPTY result and exit 0 = "clean scan" false negative.

Robust fix (decision):
1. Embed: generated `lib/src/catalog/builtin_catalog.g.dart` (gzip+base64 per JSON file, deterministic).
   Prototype `$SCRATCH/gen_embed.dart` (`dart gen_embed.dart <catalogDir> <out.g.dart>`): 6 files ->
   108 KB Dart (672 KB JSON), output byte-identical on re-run.
2. Loader order: `--catalog-dir`/config `catalog:` -> `SAROPA_SCAN_CATALOG` -> disk dir via
   `resolvePackageUri` (dev, user overlays) -> **embedded floor**. User/org dirs layer ON TOP of the floor
   (existing id+pattern override rule) instead of replacing it.
3. Experiment #8: patched scratch `loadCatalog` (missing dir -> `loadBuiltinCatalog()`), compiled exe copied
   to another dir, run from `/`: **1395 entries, 414 rules, OK**; exe size 9.5 -> 9.6 MB (+~0.1 MB).
   Note the status line still prints the nonexistent disk path: print "(built-in)" when the floor is used.
4. Guards: CI step regenerates `.g.dart` and fails on diff (also `catalog --refresh` must write both);
   a test that runs `loadCatalog` on a nonexistent dir and asserts > 0 entries; exit code 2 plus a stderr
   error when the final catalog is empty (never exit 0 with 0 rules).
5. Keep assets/ in the package for `dart run` and diffs; embedding costs compile time ~0 (27.8 s dominated by
   analyzer), JIT startup unchanged.
Distribution plan: (a) `dart pub global activate saropa_scan` once published (needs analyzer tree
resolvable on the user's SDK); (b) GitHub release exes per OS built with `dart compile exe` (needs embed,
cross-compiling unsupported: build per-OS in CI); (c) project-local `dart run saropa_scan` as dev_dependency.

## Summary of decisions
fix_data now: policy + template only (0/2 deprecations map). Plugin: phase 2, catalog-only. SARIF + analyze
machine: emit. violations.json: emit-compatible, optional ingest. Embed catalog BEFORE any exe/pub release.
