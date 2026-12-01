# 03 - Process architecture for saropa_scan

Status: research/recommendation. Sources: saropa_lints (`pubspec.yaml`, `extension/src/debug/saropaLspClient.ts`,
`doc/guides/composite_analyzer_plugin.md`), current scanner (`tool/scanner/lib/src/cache.dart`, ARCHITECTURE.md),
dart-lang/sdk issues #53402 (plugin umbrella) and #64381 (plugin memory), analysis_server_plugin changelog.

## 1. What exists today
- Scanner: CLI spawned per scan, per-file SHA-1 content cache in `.saropa_scan/cache/` (per-file findings only),
  `--progress jsonl` on stderr, isolates via `--jobs`. Extension shells out to `dart run saropa_scan scan --format json`.
  Cold start (Dart VM + parse of analyzer ^7, load catalog, read cache, rebuild cross-file clone index) is paid on every save.
- saropa_lints uses TWO channels at once: (1) analyzer plugin (`analysis_server_plugin ^0.3.15` + `analyzer_plugin ^0.14.8`,
  `analyzer >=13 <15`) so rules show in every IDE; (2) its own standalone LSP server (`bin/lsp_server.dart`, driven by
  `SaropaLspClient` via `vscode-languageclient`) with a custom `saropa/scanProgress` notification, for work the plugin
  cannot do (whole-project scans, progress, cancel). The extension also tracks `analysis_options.yaml` ownership
  (`analyzerPluginWatch.ts`) because plugin enablement is a config-file concern. saropa_lints is the proof that
  "plugin for the cheap per-file part, LSP for the rest" works in production.

## 2. Analyzer plugin (`analysis_server_plugin`) - honest capability table
| Need | Verdict |
|---|---|
| Per-file diagnostics, quick fixes, assists | Yes. Assists since 0.2.0; fixes in part files since 0.3.5; `dart fix` applies plugin fixes. Native in VS Code, IntelliJ/Android Studio, Neovim (any client of the Dart analysis server). |
| Resolved AST / types | Yes, for free (this is its strength; our catalog's `receiverType` verification would come free). |
| Cross-file clone clusters | Awkward. Rules are visitors on one unit; no project-wide pass hook. Possible only via a plugin-owned static cache fed during per-file visits, with no "all files done" signal, and invalidation is on us. Diagnostics can carry `contextMessages` pointing to other files (good for "also at b.dart:20"), but cluster tree / overview UI is impossible. |
| Long-running / whole-program work | No. Runs inside the analysis server's plugin isolate; heavy work stalls diagnostics for that context. No custom progress UI, no custom requests exposed to editors. |
| Memory | Risky. #64381: the plugin isolate resolves the whole context root even for `dart analyze <file>` (about 5x peak memory, even with an empty plugin). Large Flutter mono-repos feel it. |
| Version coupling | Hard. Each `analysis_server_plugin` release pins ONE analyzer version; plugin is compiled/run against the SDK's server. saropa_lints must support analyzer 13+14 with a pub-solver range and "frozen" 16.x lines for older SDKs. Our scanner pins analyzer ^7 - it cannot become a plugin without a major analyzer bump (and SDK >=3.11). |
| Packaging | Plugin entry `lib/main.dart` + `plugins:` block in `analysis_options.yaml`; plugin code is a dependency of the analyzed project (or pulled via `version:`) so it is bootstrapped in the USER'S pub resolution - dependency conflicts land on users. Only one plugin per context in practice (composite guide in saropa_lints); we would have to be merged into saropa_lints' plugin or fight it. |
| Crash isolation | Plugin isolate crash is restarted by server but silently loses diagnostics; poor debuggability. |
| CI headless | `dart analyze` runs it, but with #64381 costs; no SARIF, no baseline control of our own. |
Conclusion: plugin is a good DELIVERY surface for per-file "replaceable" findings (catalog hits with a fix), a bad home for clone clustering, history, project log, or fix-all-in-workspace.

## 3. Options compared
| | (a) CLI per scan | (b) Daemon, JSON-RPC stdio | (c) Analyzer plugin | (d) LSP server | (e) Hybrid |
|---|---|---|---|---|---|
| Latency on save | 1-3 s cold | 20-200 ms warm | 50-300 ms (shared AST) | = daemon | best |
| Incremental / warm state | disk cache only | in-memory + disk | analyzer's, ours ad hoc | in-memory | yes |
| Cross-file clones | recompute from cache each run | native | poor | native | native |
| Neovim / Android Studio | via CLI wrapper only | no | yes | Neovim yes; IntelliJ only via LSP4IJ/2025.x built-in LSP (not free-tier universal) | yes |
| Cancel / progress | kill process | request cancel + `$/progress` | none | `$/cancelRequest`, `$/progress` | yes |
| CI | perfect | extra mode | meh | n/a | CLI |
| Version risk | low | low | high (analyzer pin) | low | contained |
| Build cost | 0 (done) | medium | high | medium-high | medium + opt-in |

JetBrains reach: Dart plugin consumes the analysis server (so (c) shows natively, quick fixes in Alt+Enter). A true LSP
server needs LSP4IJ (third party) or JetBrains' built-in LSP API (not in Community/Android Studio historically); do NOT
build a JetBrains plugin first. Cheapest broad reach: (c) for per-file findings + SARIF import (Android Studio / Qodana
read SARIF) for clusters.

## 4. Recommendation: layered hybrid, core-first, LSP-shaped daemon
Build ONE engine (`saropa_scan_core`, pure Dart, no IO policy) and thin shells. The daemon speaks standard LSP plus
`saropa/*` extension methods, so the same binary serves VS Code, Neovim, Helix, Zed and (via LSP4IJ) IntelliJ. The
analyzer-plugin shell is optional, phase 3, restricted to catalog findings + fixes, and shares core by import.

```
 +--------------------------------------------------------------------------------+
 | Clients                                                                        |
 |  VS Code ext (vscode-languageclient)  Neovim/Helix/Zed (native LSP)  IntelliJ  |
 |  (LSP4IJ)   CI shell script / GitHub Action   Dart IDEs via analysis server    |
 +-----------+-----------------------------+----------------------+---------------+
             | LSP over stdio              | argv + exit codes    | analyzer plugin API
 +-----------v-------------+   +-----------v-----------+  +-------v----------------+
 | saropa_scan lsp  (daemon)|   | saropa_scan <cmd> CLI |  | saropa_scan_plugin     |
 | LSP + saropa/* methods   |   | = daemon core in      |  | (optional, phase 3)    |
 | diagnostics, codeAction, |   |  one-shot mode        |  | per-file rules+fixes   |
 | executeCommand, progress |   | sarif/json/md/html    |  | catalog hits only      |
 +-----------+--------------+   +-----------+-----------+  +-------+----------------+
             |                              |                      |
 +-----------v------------------------------v----------------------v---------------+
 | Engine (saropa_scan_core)                                                       |
 |  Query graph (memoized, content-hash keyed)  <-->  Scheduler (cancel, priority) |
 |   file_text -> parse -> facts(file) -> catalog_matches(file) -> findings(file)  |
 |                          \-> fingerprints(file) -> clone_index(project) -> clusters |
 |  Worker pool (isolates)  [parse/normalize/hash run in workers; crash = respawn]  |
 +-----------------------------------+---------------------------------------------+
 | Store: .saropa_scan/ (SQLite WAL or sharded JSON, single-writer lock, versioned) |
 +----------------------------------------------------------------------------------+
```

## 5. Incremental computation (Salsa-like, no framework needed)
- Inputs: `file_text(path)` keyed by SHA-1 (editor buffer overlay beats disk), `config`, `catalog_hash`, `engine_version`.
- Per-file derived queries (pure, key = input hashes): `parse`, `normalized_tokens`, `exactHash/structHash`,
  `winnow_fingerprints`, `catalog_matches`. These are already what `cache.dart` stores; extend the cache to store
  fingerprints (not just findings) so clone data survives restarts. Persist per-file; evict by content hash.
- Whole-program queries: `clone_index` = inverted index fingerprint -> {(file,range)}; maintained INCREMENTALLY: on file
  change remove its old postings, add new ones (O(changed)), recompute only clusters whose buckets were touched
  (dirty-bucket set). `clusters` is a derived view over dirty buckets; never rebuilt from scratch except on
  catalog/config/version change. Early-cutoff: if a file's new fingerprints equal the old, downstream is not invalidated.
- Revision counter per query; each request captures a revision, and a stale result is discarded rather than published.
- Resolved-type verification (resolve/type_verifier) is the expensive optional tier: run lazily on demand (codeAction
  or "verify" command), memoize by (file hash, pubspec.lock hash, SDK version).

## 6. Cancellation, concurrency, crash isolation
- Cancellation: LSP `$/cancelRequest` + token checked between files and between phases; workers get a `cancel` message
  and check a shared flag between files (isolate cannot be interrupted mid-parse; cap per-file parse with a watchdog
  and respawn the worker if it exceeds N s). Debounce didChange 150-300 ms; supersede older scans for the same scope.
- Crash isolation: parsing/normalization of untrusted source happens in worker isolates (or `Isolate.run`); an uncaught
  error or watchdog kill marks THAT file `status: parse_failed` (emit an info diagnostic, cache the failure keyed by
  hash so we do not retry every save) and the pool respawns. Native OOM kills the daemon only if a worker is in-process
  - mitigate with `--max-old-space` guard and a supervisor in the client that restarts with backoff (3 crashes/min ->
  stop and surface "Saropa Scan engine disabled"). Never let a rule throw past the per-file boundary.
- Concurrency CLI vs extension on `.saropa_scan/`: single-writer lock file (`.saropa_scan/lock`, pid+start time, stale
  detection) taken per write batch, not per run; readers never lock (atomic write-temp-then-rename; entries immutable,
  keyed by hash). If a daemon is live for the project, the CLI auto-connects to it via a discovery file
  (`.saropa_scan/daemon.json`: pid, protocol, transport) and acts as a thin client (`--no-daemon` forces standalone).
  History files stay timestamped append-only. SQLite WAL would remove most of this; evaluate vs zero-native-dep
  preference (package:sqlite3 needs a native lib; sharded JSON is acceptable below ~50k files).
- Work classes: interactive (open buffer, save) > visible-folder > background project scan > clone clustering.

## 7. Protocol (LSP + `saropa/*`), versioned
Standard: `initialize` (capabilities incl. `experimental.saropa: {protocol: "2.x", features:[...]}` both ways),
`initialized`, `shutdown`, `exit`, `textDocument/didOpen|didChange|didSave|didClose`, `workspace/didChangeConfiguration`,
`workspace/didChangeWatchedFiles`, `textDocument/publishDiagnostics` (with `relatedInformation` for clone peers, `data`
carrying finding id), `textDocument/codeAction` (+ `codeAction/resolve` to defer edit computation), `workspace/applyEdit`,
`workspace/executeCommand`, `$/progress` (workDoneProgress), `$/cancelRequest`, `window/logMessage`.
Custom (all params carry `protocol` version; unknown methods return MethodNotFound; clients check capability flag first):
- `saropa/scanProject {scope, minConfidence, since}` -> `{runId}`; progress via `$/progress` (phase, done, total, eta, cached)
- `saropa/findings {runId?|file?, kinds, cursor}` -> paged Findings (existing record schema, 1-based ranges)
- `saropa/clusters {minOccurrences, similarity, cursor}`, `saropa/clusterDetail {id}` (members, diff, suggested util)
- `saropa/fix {ruleIds?, files?, safety, dryRun}` -> `WorkspaceEdit` + `addImports` + `{blocked:[reason]}`; `saropa/undo {fixId}`
- `saropa/ignore {ruleId|hash, scope: line|file|project}` ; `saropa/exclude {list|add|remove, glob}`
- `saropa/catalog {refresh|info}`; `saropa/status` -> engine health, queue, cache stats, workers, crashes
- Notifications: `saropa/clustersChanged {dirtyIds}`, `saropa/runComplete {summary}`, `saropa/engineWarning`.
Versioning: semver `protocol` (major break, minor additive); server advertises min/max; client picks; mismatch -> clear
error + CLI fallback. Finding/SARIF schema versioned separately (`schemaVersion`) so reports outlive the daemon.
Transport: stdio default; `--socket`/`--pipe` only for the CLI-attach discovery file. Existing `--progress jsonl`
stays for CLI back-compat and is generated from the same progress events.

## 8. Headless CI
CLI stays first-class and daemon-free: `saropa_scan scan --format sarif --baseline --changed-since <ref>`, exit codes
0/1/2, deterministic ordering, no network, warm via cached `.saropa_scan/cache` (CI cache key = engine_version +
catalog_hash + lockfile hash). Same engine code path in one-shot mode => CI results equal IDE results (add a conformance
test: daemon output == CLI output on fixtures). SARIF upload covers GitHub code scanning and Android Studio/Qodana views.
Do not require the analyzer plugin in CI (memory issue #64381).

## 9. Migration steps (each shippable, none breaks the CLI)
1. Extract `saropa_scan_core` API (queries over `Finding`/fingerprints, no `exit()`/stdout); CLI becomes a thin shell.
   Persist fingerprints in the cache (bump `cacheFormatVersion`). Add `engine_version` to cache key.
2. Introduce the query/revision layer + incremental clone index + dirty buckets; benchmark on a large Flutter app
   (target: save-to-diagnostic < 300 ms warm, 4k files cold index < 20 s with `--jobs`).
3. Add worker pool with watchdog + parse_failed status; add lock file + atomic writes; `daemon.json` discovery.
4. Ship `saropa_scan lsp` (stdio). Implement didOpen/didChange/didSave diagnostics, codeAction, `saropa/scanProject`,
   `saropa/clusters`, `saropa/fix`, progress, cancel. Add protocol capability negotiation.
5. Extension: replace spawn-per-scan with `vscode-languageclient` (copy the lifecycle pattern of saropa_lints'
   `saropaLspClient.ts`: resolve dart, version gate, output channel, backoff restart); keep CLI spawn as fallback when
   the server is missing/too old. Cluster tree view driven by `saropa/clusters` + `clustersChanged`.
6. Docs + snippets for Neovim (`vim.lsp.config`), Helix, Zed; publish a LSP4IJ template for IntelliJ/Android Studio.
7. Optional: `saropa_scan_plugin` for per-file catalog findings+fixes inside the analysis server. Decide AFTER bumping
   scanner to a supported analyzer line (currently ^7; plugin needs the 13/14 line) - or integrate as a rule pack in
   saropa_lints (METRICS_LINTS_INTEGRATION.md) instead of a second plugin, since only one plugin per context is practical.
Risks/open questions: analyzer ^7 -> 13+ migration cost; Dart AOT-compiled daemon binary for faster start (`dart compile
exe` per platform vs `dart run`); how to avoid double-reporting if both plugin and daemon run (suppress daemon diagnostics
for rule ids owned by the plugin via capability handshake).
