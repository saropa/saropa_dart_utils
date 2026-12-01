# 05 Extensibility and catalog distribution (research)

Scope: how rule catalogs are packaged, versioned, layered and extended for saropa_scan.
Current state: catalog is JSON at `tool/scanner/assets/catalog/*.json`, read from disk, so a
compiled exe (`dart compile exe`) cannot find it. Dart `Isolate.resolvePackageUri` and
`Platform.script` do not work inside an AOT exe the same way, so never rely on tool-relative paths.

## 0. Prior art (what to steal)
- Dart data-driven fixes: one `lib/fix_data.yaml` per package, top-level `version` (FORMAT version,
  not package version) + `transforms` list (title, date, element{uris,class,method}, changes[rename...]).
  The library ships its own migrations, the consumer's analyzer finds them via package_config.
  Lesson: ship rules WITH the library; lesson to avoid: no package-version range, so applicability is
  guessed (Flutter groups by comment). We add real `since`/`until` ranges.
  Src: https://github.com/flutter/flutter/wiki/Data-driven-Fixes ,
  https://dart.googlesource.com/sdk/+show/stable/pkg/analysis_server/doc/implementation/data_driven_fixes.md
- OpenRewrite: declarative YAML recipes live in `META-INF/rewrite/*.yml` inside a jar; consumers add the
  artifact coordinate (plugin `recipeArtifactCoordinates`) and recipes are discovered from the classpath;
  recipes compose other recipes by name. Lesson: pack = versioned artifact, composable by id.
  Src: https://docs.openrewrite.org/running-recipes/popular-recipe-guides/authoring-declarative-yaml-recipes
- Renovate presets: JSON(5) config shared via `extends: ["github>org/repo#1.2.3"]`, nestable, tag-pinnable.
  Lesson: org-wide sharing by git ref + pin is enough; no registry required.
  Src: https://docs.renovatebot.com/config-presets/

## 1. Packaging and distribution (decision: ONE pack format, four transports)
Pack format `saropa_pack/1`: a directory or single `.yaml`: `pack.yaml` (id, version, format,
scanner range, targets: `{package: saropa_dart_utils, range: ">=0.5.0 <2.0.0"}`), `rules/*.yaml`,
`fixtures/<rule>/{before.dart,after.dart,negatives/*.dart}`, `CHANGELOG.md`, optional `SIGNATURE`.
Rules are DATA (match pattern + replacement template + import + guards), never code.

Transports, resolved in this order, merged by pack id (higher precedence wins):
1. Built-in: generated Dart const (`lib/src/catalog/builtin_catalog.g.dart`, JSON string literal or
   gzip base64) produced by the generator at build; exe always has a floor catalog. Also keep the JSON
   in assets for dev and diffing. `catalog --refresh` regenerates both; CI fails if they differ.
2. Library-shipped (the Flutter fix_data model): `tool/saropa_scan/pack.yaml` (+rules) inside
   saropa_dart_utils, or in ANY package in package_config (`<pkg>/tool/saropa_scan/`). Scanner reads
   `.dart_tool/package_config.json`, so a project depending on `collection` 1.19 gets the pack that
   ships with that exact version, and the util catalog always matches the util version installed.
   This is the strongest consistency story: rules cannot suggest APIs that are not there.
3. Standalone pack packages: `saropa_scan_rules_<pkg>` (pub, dev_dependency) also found via
   package_config; same layout. Community packs live here.
4. Explicit sources in config: `packs: [{git: url, ref: v1.2.0}, {path: ../org_rules}, {pub: name, version: ^1}]`
   fetched into `~/.cache/saropa_scan/packs/<hash>/`, with lockfile `saropa_scan.lock` (pack id, version,
   content sha256) committed so CI is reproducible. `--offline` refuses unlocked packs.
Trust: packs are data, so worst case is a bad rewrite, still gated by verification (see 2). Signing:
v1 = sha256 pinning in the lockfile (TOFU, review diff on update); v2 = optional minisign/sigstore
signature checked against `trusted_keys` in org config. Unsigned packs from git/path require
`allow_unsigned: [id]` outside the built-in/package_config transports. Never execute pack code (see 5).

## 2. Packs for other packages (general "replace boilerplate with package X" engine)
Ship first-party packs for collection (`firstWhereOrNull`, `whereNotNull`, `groupBy`), intl
(manual DateFormat/number code), rxdart (manual stream combos), flutter_bloc, characters, path.
Each rule requires a `requires:` clause: `{package: collection, range: ">=1.17.0"}`. A rule whose target
package is not in pubspec.lock is "suggest-add-dependency" tier (info only, opt-in), never auto-fix.
Contribution workflow (PR to the pack repo, bot-checked):
- Mandatory gates (CI `saropa_scan rules verify`): >=1 positive fixture (before->after), >=2 negative
  fixtures (near-misses that must NOT fire), after-file must analyze clean (`dart analyze`) with the
  target package resolved, semantic-equivalence note (null-safety, evaluation order, side effects)
  in the rule's `rationale`, idempotency (apply twice = no-op), no overlap/conflict with another rule
  on the fixture corpus, perf budget per rule on a reference corpus, and a changelog entry.
- Rule enters as `experimental` (report-only, hidden by default). Promotion to `stable` needs: N weeks
  + run over a corpus of top pub packages with zero analyzer regressions and reviewed sample of hits.
- CODEOWNERS per pack; `saropa_scan rules new` scaffolds rule + fixtures to lower contribution cost.

## 3. Config layering and precedence
Lowest to highest: built-in defaults < pack defaults < org config (git/pack-provided `org.yaml`) <
user `~/.config/saropa_scan/config.yaml` (XDG; `%APPDATA%` on Windows) < project `saropa_scan.yaml` <
folder-level `saropa_scan.yaml` (nearest ancestor wins, merged up the tree) < inline comment
`// saropa_scan: ignore <id> -- reason` / `ignore-file` < CLI flags (explicit, one-run).
Merge semantics: maps deep-merge, scalars override, lists replace unless `+key:` / `-key:` append/remove
(avoids silent surprises). Exception: an org can mark keys `locked: true` (e.g. security rules,
banned unsafe-fix mode) so lower layers cannot weaken them; violations are reported, not silently
ignored. `saropa_scan config explain <file> <rule>` prints the winning value and its source layer
(essential for debuggability). Per-rule options: `rules: {id: {severity, enabled, options: {...}, paths:
{include, exclude}}}`; options are declared in the rule schema with type/default/range and validated
at load (unknown key = error with did-you-mean). Whole-pack toggles: `packs.<id>.enabled`, tier defaults.

## 4. Rule lifecycle, IDs, reproducibility
- Status: `experimental` (report-only, off in CI gate) -> `stable` -> `deprecated` (still works, warns,
  `replacedBy:`, removal no earlier than 2 minor catalog versions) -> `removed` (tombstone kept so the ID
  is never reused). IDs are immutable, namespaced `pack.area.name` (e.g. `sdu.string.isBlank`); renames
  via `aliases:` so old suppressions keep working. Semantics change = new ID, not edit.
- Severity defaults by tier: safe-autofix = info/hint, behavior-nuance fix = suggestion (warning in strict),
  suggest-only/needs-dependency = hint, metrics/clones = informational; project may raise/lower.
- Each pack has `CHANGELOG.md` machine-readable (`added|changed|deprecated|removed|fixed` by rule id);
  `saropa_scan catalog diff A B` renders it, and the scanner prints "N new rules since your last run".
- Reproducibility: every report (JSON/SARIF/HTML) records `scannerVersion`, `catalogVersion` (composite),
  per-pack `{id, version, sha256, source}`, config hash (resolved, layered), and dependency
  versions read from the lockfile. `--catalog-lock` / `scan --replay report.json` re-resolves exactly
  those packs. Cache key (already file hash + catalog hash) uses the composite hash.

## 5. Custom detector extension points (safety first)
Three tiers, increasing power and risk:
1. Declarative (default, safe): YAML patterns over the normalized AST/token stream, with guards
   (type predicates, `notInside`, `argCount`, `literal`, `regex` on names). Covers most rules.
2. Built-in detector profiles with parameters: metrics (cyclomatic/cognitive thresholds), dead-code, clone
   (min tokens, type-1/2/3 mode). Packs can only set options and thresholds, not alter the algorithm.
3. Dart-API plugin (opt-in, trusted only): a package exposing `abstract class Detector { id; Set<NodeKind>
   interests; void visit(Node, Reporter) }` over a STABLE, read-only, versioned `saropa_scan_api` AST
   facade (not analyzer internals). Run out-of-process: scanner spawns the plugin as an isolate or
   subprocess speaking JSON over stdio (like analyzer_plugin / LSP), with timeout, memory cap,
   no write access, and detectors can only emit findings; fixes must be declarative edits that the core
   validates (range within file, parses after apply) before application. Requires `allow_plugins:
   [id]` in org/user config, never from a project file alone, and pinned by lockfile hash. Because
   exes cannot load Dart code dynamically, plugins are a separate process; this also keeps the sandbox.

## 6. Version compatibility and dependency awareness
- Three version axes: scanner (semver), pack format (`saropa_pack/N`, integer), pack/catalog (semver).
  Rules: scanner supports format N and N-1; a pack declares `scanner: ">=x <y"`; scanner refuses
  too-new formats with an upgrade hint and ignores unknown optional fields (forward-compat), errors on
  unknown required ones. Matrix lives in `docs/compat.md`, generated by CI by running every released
  pack against the last 3 scanner versions on the fixture corpus.
- Util version awareness: read `pubspec.lock` (authoritative resolved version) and `pubspec.yaml` (the
  constraint); fall back to package_config. Each rule/util entry has `since: 0.4.0` (and `until:` if
  removed), generated from the library's own git history/changelog by the generator, not hand-typed.
  Filter: suggest only if `since <= installed`. If the util exists in a NEWER version than installed
  and the pubspec constraint allows it: finding becomes "available after `dart pub upgrade
  saropa_dart_utils`" and the scanner can offer a bump (`dart pub add saropa_dart_utils:^x`) as a
  separate, explicit, previewable action (never silent), checking the bump's own breaking changes via
  the pack's `deprecated`/`removed` entries. If the package is absent: offer `dart pub add`.
  Monorepos/workspaces: resolve per package root, each with its own lockfile.
- Pack<->library coupling: the library-shipped pack (transport 2) is versioned WITH the library, so
  cross-version drift is impossible for first-party rules; the built-in floor catalog is tagged with the
  newest util version it knows, and the report warns when installed > known ("catalog may be stale").

## Open questions / recommendations
1. Build order: built-in const + package_config discovery first (fixes the exe bug, unlocks
   `tool/saropa_scan/` in this repo), then lockfile + git/path packs, then signing, then plugins.
2. Confirm AST facade stability promise before publishing `saropa_scan_api` (semver commitment).
3. Decide if rules support multi-file/cross-file transforms (import add/remove only in v1).
4. Telemetry-free corpus check for promotion gates needs a hosted job (pub top-N packages).
