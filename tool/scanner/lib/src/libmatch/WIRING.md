# libmatch/ wiring (library clone matching)

Flags project code that is a (near-)copy of a `saropa_dart_utils` member and derives the exact
replacing call. Complements the hand-written catalog: the corpus is every public extension member,
getter, static method and top-level function under the util package's `lib/`.

Already wired (no action needed): `lib/src/commands/group_libmatch.dart` registers `libmatch`
(`runner_wiring.dart` already spreads `libmatchCommands()`).

## CLI

```
saropa_scan libmatch [path] [--min-similarity 0.85] [--preset strict|balanced|loose]
    [--format text|json|jsonl|sarif|md|html] [--include-unproven] [--no-diverges] [--no-literals]
    [--derive-catalog out.json] [--flutter auto|yes|no] [--lib <util lib dir>] [--index libindex.json]
    [--no-catalog-dedupe] [--explain] [--no-cache]
saropa_scan libmatch --build-index [--lib <util lib dir>] [--out assets/catalog/libindex.json]
```

Exit 0 = nothing found, 1 = findings, 2 = usage / no index. `json` keeps the extra `libmatch`
evidence object and `fix.importSymbols` (the shared `Finding` model has no slot for them);
the other formats go through `report.dart`.

## Findings (contract JSON, kind `replaceable`)

| ruleId | meaning | fix safety |
|---|---|---|
| `lib.<category>.<member>` | exact copy modulo renaming (tier `exact`) | `safe` only when the round-trip proof passes, else dropped (`--include-unproven` keeps it as `review`) |
| `lib.<category>.<member>` | same but literal(s) differ (tier `literal`) | `review` |
| `lib.<category>.<member>.diverges` | >= similarity but not identical (tier `near`), severity `warning`, message lists the differing tokens (e.g. "your version lacks `if (this.isEmpty) return ...`") | `review` call when every parameter binds, else no fix |

`fix.addImports` = `package:saropa_dart_utils/saropa_dart_utils.dart` when the member is reachable
through the barrel's export closure (honours `show`/`hide`), else the specific file URI.
`fix.importSymbols` = extension/class name (or function name). Confidence: exact+proof 0.93-0.97,
literal 0.55-0.75, near 0.4-0.85 (x0.9 without a fix). Near copies are never `safe`.

## Candidate providers (`--candidates kgram|ulf|both`, default `both`)

Retrieval (step 4 below) can come from the k-gram vote, from ULF structural hashes (`ulf_candidates.dart`, see
`plans/scanner/unified/07_ulf_benchmark.md`), or both. Everything after retrieval (windows, unify, call builder, effect check,
round-trip proof, emission) is shared. `--ulf-levels 1|2|3` (default 2) bounds the hash level used for candidates.
`libindex.json` carries an optional `ulf` key (hashes of every matchable member body); files without it still load and the hashes
are computed on first use. `LibMatchOptions.candidates` is part of the per-file cache key.

## Pipeline

1. `util_index_builder.dart` parses `lib/` (analyzer `parseString`): signature (receiver/`on` type,
   params incl. named/optional/defaults, return type, async), body with implicit `this` rewritten to
   `__recv`, doc summary, barrel/specific import, Flutter dependence (transitive imports),
   `@Deprecated`. Template tokens come from the shared `normalize/normalize.dart` (locals -> `$k`,
   literals kept for exact compare, abstracted for retrieval); params are holes.
2. `util_index.dart` stores/loads it (`libindex.json`, version `libIndexVersion`) and builds the
   inverted k-gram (k=4) index of each member's *anchor* grams (grams without holes).
3. `project_unit.dart` normalises a project file once and lists syntactic windows: every expression
   node and every contiguous statement run (also whole-block prefixes/suffixes).
4. `lib_matcher.dart` votes anchor grams -> candidate regions -> windows; per window: exact unify,
   literal-tolerant unify, else banded-free LCS alignment (size-corrected threshold
   `S + (1-S)*c/sqrt(n)`, `options.dart`) for `.diverges`.
5. `call_builder.dart` builds the call (receiver parenthesised when needed, named/optional params,
   defaults dropped when the bound literal equals the default), conservative effect check (an
   impure argument may not be duplicated, evaluated lazily, or accompany another impure argument),
   declared-type check (nullable -> non-null, core type clash), self-recursion guard, "declared in
   the replaced code but used later" guard.
6. `roundtrip.dart` inlines the util body at the call site with the bound arguments, canonicalises
   with the shared normaliser and compares token for token (literals by value, interpolation
   modulo consistent renaming, type parameters bound once, redundant argument parentheses
   ignored). Only a pass makes the fix `safe`.
7. `merge.dart`: `mergeWithCatalog(catalogFindings, libFindings)` prefers catalog findings;
   agreeing ones get `corroboratedBy` and +0.03 confidence. `deriveCatalogEntries` turns proven
   matches into candidate catalog rules (expression utils without locals only).

## Index sources (loader order, `loadLibIndex`)

`--index` file; `--lib` dir (built, cached); prebuilt `assets/catalog/libindex.json`
(`defaultCatalogDir()`, honours `SAROPA_SCAN_CATALOG`); embedded copy
(`builtinCatalogTexts()['libindex.json']`); `SAROPA_DART_UTILS_LIB`; the installed package found via
`<root>/.dart_tool/package_config.json` (built, cached in `.saropa_scan/libindex/index-v<N>-<hash>.json`,
keyed by the content hash of `lib/`). A pure project therefore needs neither the util sources nor
a prebuilt artefact when the pub package is installed.

### Action for the `catalog` owner (cli.dart)

* `catalog --refresh`: after regenerating `generated.json`, also call
  `writeLibIndexFile(<repo>/lib, '<catalogDir>/libindex.json')` (or run
  `saropa_scan libmatch --build-index`). The file is ~1.4 MB (~270 KB gzip).
* `tool/gen_embed.dart` already embeds every `assets/catalog/*.json`, so the AOT executable then
  carries the index; `loadCatalogTexts` ignores it (no `entries`). Regenerate
  `builtin_catalog.g.dart` after `--refresh`.
* Export from `lib/saropa_scan.dart`: `export 'src/libmatch/libmatch.dart';`
* Optional: run libmatch inside `scan --deep`: `LibMatchRunner(root:, index:, options:, config:).run()`
  returns Finding JSON maps; merge with `mergeWithCatalog`.

## Swapping the unifier

`Unifier` (unifier.dart) is the seam: `unify(UnifyTemplate, UnifyTarget, {exactLiterals})` returns
hole -> project token range (+ local bijection + literal diffs) or null. `SimpleUnifier` is a
backtracking token unifier whose holes may only bind AST expression spans. To use the stronger
anti-unifier in `clones/au/`: implement `Unifier` on top of it (template tokens + holes in,
`UnifyResult.holes` out) and pass `LibMatcher(index, unifier: AuUnifier())`. Everything else
(retrieval, call building, proof) is unchanged.

## Caches and efficiency

* `.saropa_scan/libmatch/cache.json`: per-file findings keyed by sha1(content) under one key of
  (index version, lib hash, option string); a changed file, index or threshold invalidates only
  what it must. `.saropa_scan/libindex/`: built index per lib content hash.
* Files are processed one at a time (bounded memory), files > 1 MB skipped, excludes / `.gitignore` /
  `lowPriority` (`skip` drops, `low` scales confidence and downgrades `safe`) as in the main scan,
  the util package's own `lib/` is skipped, progress via `RunContext.progress` (`libmatch` phase).
* ~20 ms/file after JIT warm-up; index build ~2 s (or ~80 ms to load the prebuilt file).

## Tests / benchmark

`dart test test/libmatch` (fixture util lib: exact+renamed, reformatted, literal-changed, missing
guard, decoys, side-effect rejection, Flutter-only util, type conflicts, recursion guard, cache,
index round trip, package_config, unifier swap, merge, derive-catalog, command).
`dart run test/libmatch/libmatch_benchmark.dart [--lib ../../lib] [--n 100] [--decoys lib/src]`
mutates real util members (rename + reformat/comments + wrap in a local helper; variants for
literal change and removed guard) and reports recall / precision; unrelated sources are decoys.

## Known limits

* Types are not resolved: `safe` = syntactic proof; only declared types of single-identifier
  arguments are compared. Pair with `resolve/` for typed verification.
* Utils that are async/generator, void, have no final `return`, use `super`, function-typed
  parameters or record patterns are indexed but not matched. Bodies < 12 tokens (< 16 with < 2
  informative identifiers) are left to the catalog.
* A block util only matches a contiguous run of statements ending in `return`; project code that
  assigns the result to a variable instead is not replaced. Expression utils do not match
  multi-statement equivalents (no semantic canonicalisation).
* Contextual identifiers the shared normaliser does not rename (`part`, `source`, `set`, ...)
  are handled for locals/params; as record-pattern variables they block a match.
* Single process (no isolates); near-miss alignment is O(n*m) per candidate window.
