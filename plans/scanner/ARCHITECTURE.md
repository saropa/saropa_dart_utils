# saropa_scan — architecture contract (shared by all workstreams)

Goal: find code in a Dart project that duplicates `saropa_dart_utils`, auto-migrate it,
find repeated code that *should* become a util, and surface it via CLI + VS Code.

## Layout (separate package so the published library gains no deps)
```
tool/scanner/                  Dart package `saropa_scan` (own pubspec; deps: analyzer, args, crypto, path, yaml)
  bin/saropa_scan.dart         CLI entry (WS-A owns)
  lib/src/normalize/           WS-A  AST -> canonical token stream
  lib/src/hash/                WS-A  fingerprints (exact, structural, winnowing)
  lib/src/catalog/             WS-A  util catalog: patterns -> util call + import
  lib/src/match/               WS-A  match project code against catalog
  lib/src/clones/              WS-B  repetition / clone detection -> "should be a util"
  lib/src/fix/                 WS-C  rewrite + import insertion + dry-run/diff/undo
  lib/src/report/              WS-A  JSON/SARIF/Markdown/HTML writers, project log
  lib/src/wow/                 WS-E  extra features
extension/                     WS-D  VS Code extension (TypeScript), shells out to CLI
test/ under each package; fixtures in tool/scanner/test/fixtures/
```

## Normalization (heuristics: ignore names, comments, spacing)
Parse with `package:analyzer` (parseString, no resolution needed for speed; resolved mode optional).
Canonical token stream: drop comments/whitespace; rename local vars/params to positional
`$0,$1..` by first use; keep literal *kind* (and value for catalog-significant literals like
`0`, `''`, `1000`); keep operators, control flow, method names on non-local receivers.
Normalize equivalences: `a != null` / `null != a`, `!x.isEmpty` vs `x.isNotEmpty` only if catalog says so,
`final`/`var`/type annotations stripped, trailing commas, parenthesised exprs, `this.`.

## Hashing
- `exactHash`: SHA-1 of canonical token stream (Type-1/2 clones, catalog matching).
- `structHash`: tokens with literals also abstracted (Type-2/3 candidate bucket).
- Winnowing (k-gram, window w) over tokens for near-miss clones. Default k=12,w=8, min 6 statements.

## Catalog entry (JSON, generated from lib/ by WS-A + hand-curated seeds)
```json
{ "id":"string.isNullOrEmpty", "util":"StringUtils.isNullOrEmpty? -> extension member",
  "import":"package:saropa_dart_utils/string/string_extensions.dart",
  "pattern":"<canonical token string or AST template with $1 holes>",
  "replacement":"$1.isNullOrEmpty", "receiverType":"String?", "confidence":0.9,
  "safety":"safe|review|unsafe", "notes":"" }
```
Catalog lives at `tool/scanner/assets/catalog/*.json`; a generator (extends tool/gen_capabilities.dart)
refreshes it from `lib/`. Existing `tool/suggest_saropa_utils*.dart` regexes are migrated into it.

## Finding (the single interchange record; JSON-lines and SARIF both derive from it)
```json
{ "kind":"replaceable|duplicate|near-duplicate|wow:<name>", "ruleId":"string.isNullOrEmpty",
  "file":"lib/a.dart", "range":{"startLine":10,"startCol":5,"endLine":10,"endCol":42},
  "severity":"info|warning", "message":"...", "snippet":"...", "hash":"...",
  "fix":{"safety":"safe|review|unsafe","edits":[{"file":"lib/a.dart","range":{...},"newText":"x.isNullOrEmpty"}],
         "addImports":["package:saropa_dart_utils/string/string_extensions.dart"]},
  "related":[{"file":"..","range":{..}}], "confidence":0.0 }
```
Lines/cols are 1-based. Edits are non-overlapping; applied bottom-up per file.

## CLI (WS-A owns entry; subcommands call into other workstreams)
```
saropa_scan scan   [path] [--format text|json|sarif|md|html] [--min-confidence] [--changed-since <git-ref>] [--baseline f]
saropa_scan fix    [path] [--safety safe|review] [--dry-run] [--rule id]  (WS-C)
saropa_scan dupes  [path] [--min-statements 6] [--min-occurrences 3] [--similarity 0.85] (WS-B)
saropa_scan catalog --refresh
saropa_scan init   (writes saropa_scan.yaml: include/exclude, severities, ignore rules)
```
Exit codes: 0 clean, 1 findings at/above threshold, 2 tool error.
Logging: every run writes `<project>/.saropa_scan/last_run.json`, `run.log`, and `history/<ts>.json`
(add `.saropa_scan/` to .gitignore suggestion). Suppress inline with `// saropa_scan:ignore <ruleId>`.

## VS Code (WS-D)
Spawns `dart run saropa_scan scan --format json`, maps Findings -> `DiagnosticCollection` (Problems panel),
`CodeActionProvider` quick fixes ("Replace with X", "Replace all in file/workspace", "Ignore"), tree view of
duplicate clusters, status bar, scan-on-save (incremental), command palette (Scan workspace, Fix all safe, Open report).

## Rules for all workstreams
- Work ONLY inside your owned directories. Do not edit another workstream's files; code against the contract above
  and stub missing pieces behind interfaces in your own dir if needed.
- Do NOT run git commit/push. The orchestrator commits.
- Every module needs tests (`dart test` / extension unit tests) and must pass analyzer with no warnings.
- Be honest: report what ran, what failed, what is stubbed.

## Contract extensions (from WS-C)
- `fix.importSymbols`: optional `{ "<uri>": ["Name", ...] }` — symbol names the import provides. Required to safely
  extend `show` / trim `hide` combinators and to detect name clashes; without it, fixes on files whose existing import
  has `show`/`hide` are blocked. The catalog should emit it.
- `fix.edits[].oldText`: optional original text at the range; the fixer skips the edit as stale if it differs.
- Re-scan between fix runs; stale findings can double-apply when the replacement contains the original text.

## Large projects: progress, speed, excludes (contract v2)
**Progress protocol** — `scan`/`dupes`/`fix` accept `--progress jsonl`; they then write one JSON object per line to
**stderr** (stdout stays the report). Events:
`{"event":"start","phases":["discover","scan","clones"],"files":N?}`
`{"event":"progress","phase":"scan","done":120,"total":4000,"file":"lib/a.dart","elapsedMs":900,"etaMs":2500,"cached":80}`
`{"event":"done","summary":{...},"elapsedMs":..}`; `{"event":"error","message":..}`. Emit throttled (<=10/s).
Governor events may appear anywhere on the same stream (consumers must ignore unknown/uninteresting events): `{"event":"lock","state":"waiting|acquired|attached|busy|slot-waiting|slot-acquired|recovered|unavailable",..}` (single-flight lock) and `{"event":"throttle","reason":..,"jobs":..,"sleepMs":..,"elapsedMs":..}` (resource throttle). `done` stays monotonic within `progress`.
Without the flag, a TTY gets a single-line progress bar on stderr; non-TTY prints nothing.
**Speed** — content-hash cache `.saropa_scan/cache/` (key: file hash + catalog hash + relevant config; per-file findings only;
clone/cross-file results recomputed from cached per-file fingerprints). `--jobs N` (default cores-1) via isolates, batch
files per isolate. Cheap pre-filter: skip a file without parsing unless it contains a token any catalog rule needs.
Honour `.gitignore` by default (`--no-gitignore`). SIGTERM must stop promptly and flush the cache.
**Excludes** — config `exclude:` globs (already exist) + repeatable `--exclude <glob>` + `--exclude-from <file>`;
`saropa_scan exclude list|add <glob>|remove <glob>` edits saropa_scan.yaml (comment-preserving). Extension passes its
`saropaUtils.exclude` setting through `--exclude` and its UI uses the `exclude` subcommand.
