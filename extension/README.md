# Saropa Dart Scanner (VS Code)

Shows `saropa_scan` findings in VS Code: hand-written code that a [`saropa_dart_utils`](https://pub.dev/packages/saropa_dart_utils) call replaces, and repeated code that should become a shared util. Extension id: `saropa.saropa-dart-scanner` (version 0.1.0). Commands, views and settings use the `saropaScanner.` prefix.

## Status

Pre-release. The extension compiles, type-checks and has unit tests for its pure logic (`npm test`, no Dart needed), but it has **never been run in an Extension Development Host** and has not been published to the Marketplace. Treat it as untested in a live editor. Known limitations:

- Virtual workspaces are not supported (the scanner runs a local Dart process on files on disk).
- Untrusted workspaces are supported only in a limited way (see Workspace trust).
- The extension activates only when the workspace contains a `pubspec.yaml` (root or one folder down).
- There is no lints/envelope join with other Saropa tools yet.
- The extension needs the scanner CLI installed separately; it does not bundle it.

## Features

- **Findings view**: one "Saropa Scanner" view in the Explorer (collapsed by default, no activity-bar container). "Group Findings By..." in its title bar switches between rule, folder, kind and duplicate cluster; the choice is remembered per workspace. The title bar also has Scan Workspace, Open Report Screen and Open Settings; the overflow menu has Fix All Safe, Find Duplicates, Open HTML Report, Refresh Catalog and Show Run Log. An empty view offers Scan Workspace, Find Duplicates and Open Settings.
- **Problems panel**: one diagnostic per finding (`source: saropa_scan`, `code: <ruleId>`, related occurrences as related information), capped by `saropaScanner.maxFindings`.
- **Quick fixes**: "Replace with ...", "Replace all <rule> in file", "Replace all <rule> in workspace (safe only)", and "Ignore <rule> here" (inserts `// saropa_scan:ignore <ruleId>`). Imports from the finding's `fix.addImports` are added; if the CLI did not place them, the extension inserts them after the last import, library directive or leading comments. Fixes are VS Code edits, so the editor's own undo applies.
- **Explorer "Add to Exclude List"**: right-click a file or folder to add it to `saropaScanner.exclude`; it also runs `saropa_scan exclude add` to mirror the glob into `saropa_scan.yaml`. "Edit Exclude List" removes entries.
- **Report screen** ("Open Report Screen"): summary cards, findings by rule/folder/kind, severity and low-priority filters, click-through to code, duplicate clusters with the suggested util, adoption trend from `.saropa_scan/history`, and export to JSON, Markdown or CSV in `.saropa_scan/exports/`.
- **Progress**: a cancellable notification (`withProgress`) fed by the CLI's `--progress jsonl` events, plus a transient status bar item (percent while running, finding count while findings exist, hidden when clean). Clicking it opens the Report. "Cancel Running Scan" stops a run; starting a new run cancels the previous one.
- **Scan on save**: scans only the saved file, debounced (`scanOnSaveDebounceMs`), never preempts a workspace run, and is skipped when free memory is below `minFreeMemoryMb`.
- **Doctor**: runs `saropa_scan doctor --json` and prints each check (with fix hints) to the output channel; a warning appears if there are blockers. Use it first when nothing works.
- **Explain This Finding**: runs the CLI `explain` for the selected finding, or for the cursor line of the active Dart file, and prints the result to the output channel.
- **Logs**: reads and writes `.saropa_scan/` (`run.log`, `last_run.json`, `history/`, `report.html`).

## Requirements

- VS Code 1.85 or newer.
- The Dart SDK, and the `saropa_scan` CLI from this repository. The CLI is not published to pub.dev. Build it from a checkout of `saropa_dart_utils`:

```bash
cd tool/scanner
dart pub get
dart run saropa_scan:saropa_scan --help   # sanity check
```

Then point the extension at it. Open Settings and set `saropaScanner.scannerPath` to the scanner package folder (for example `tool/scanner`; relative paths resolve against the workspace folder). `saropaScanner.command` (default `dart run saropa_scan:saropa_scan`) is run with that folder as working directory. To use a compiled binary instead (`dart compile exe bin/saropa_scan.dart -o saropa_scan`, see `tool/scanner/docs/USER_GUIDE.md` for catalog notes), set `saropaScanner.command` to the binary path.

## Workspace trust

Scanning runs an external command, so the extension declares limited support for untrusted workspaces: scanning is disabled until you trust the folder, and a prompt offers "Manage Workspace Trust". `saropaScanner.command` and `saropaScanner.scannerPath` are machine-scoped (and listed as restricted configurations), so a workspace's `.vscode/settings.json` cannot change them; set them in your user settings. The HTML report also needs a trusted workspace.

## Commands

| Title | Command id |
| --- | --- |
| Scan Workspace | `saropaScanner.scanWorkspace` |
| Scan File | `saropaScanner.scanFile` |
| Find Duplicates | `saropaScanner.runDupes` |
| Fix All Safe | `saropaScanner.fixAllSafe` |
| Open HTML Report | `saropaScanner.openHtmlReport` |
| Show Run Log | `saropaScanner.showRunLog` |
| Refresh Catalog | `saropaScanner.refreshCatalog` |
| Doctor | `saropaScanner.doctor` |
| Explain This Finding | `saropaScanner.explainFinding` |
| Cancel Running Scan | `saropaScanner.cancel` |
| Reveal Finding | `saropaScanner.revealFinding` |
| Open Report Screen | `saropaScanner.openReport` |
| Add to Exclude List | `saropaScanner.excludeAdd` |
| Open Settings | `saropaScanner.openSettings` |
| Group Findings By... | `saropaScanner.groupBy` |
| Edit Exclude List | `saropaScanner.excludeList` |
| Fix Finding | `saropaScanner.fixFinding` |

`revealFinding` and `fixFinding` are hidden from the Command Palette (they take a finding `{id}`); `scanFile` appears for Dart files, in the editor and Explorer context menus.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `saropaScanner.command` | string | `dart run saropa_scan:saropa_scan` | Command used to launch the scanner CLI. Run with the scanner package as working directory unless scannerPath is set. **Machine-scoped.** |
| `saropaScanner.scannerPath` | string | `""` | Directory of the saropa_scan package (e.g. tool/scanner). Relative paths resolve against the workspace folder. Used as cwd for the command; empty means the workspace folder. **Machine-scoped.** |
| `saropaScanner.minConfidence` | number | `0.7` | Minimum finding confidence (0-1). |
| `saropaScanner.safetyLevel` | string (safe, review) | `safe` | Highest fix safety level applied by bulk fixes. |
| `saropaScanner.lowPriority.mode` | string (skip, low, normal) | `low` | How tests, examples and tooling are treated: report separately (low), skip, or treat as normal. |
| `saropaScanner.lowPriority.globs` | array | `["**/test/**", "**/integration_test/**", "**/*_test.dart", "**/example/**", "**/benchmark/**", "**/tool/**"]` | Globs identifying low-priority code (tests, examples). Used to filter the Report screen. |
| `saropaScanner.jobs` | number | `0` | Parallel scan jobs passed as --jobs. 0 lets the scanner choose (cores minus one). |
| `saropaScanner.dupes.complexityWeight` | boolean | `true` | Rank duplicate clusters by code complexity as well as size. Off passes --no-complexity-weight. |
| `saropaScanner.fix.comment` | string (off, brief, full) | `brief` | Provenance comment the CLI leaves at each fixed site (fix --comment). |
| `saropaScanner.fix.git` | boolean | `false` | Let the CLI fix command commit applied fixes with provenance trailers. Off passes --no-git. |
| `saropaScanner.fix.commitPer` | string (rule, cluster, run) | `run` | Commit granularity when saropaScanner.fix.git is on (fix --commit-per). |
| `saropaScanner.exclude` | array | `["**/build/**", "**/.dart_tool/**", "**/*.g.dart"]` | Glob patterns excluded from scanning (passed as --exclude). Use the Explorer context menu "Add to Exclude List" or the "Edit Exclude List" command. |
| `saropaScanner.scanOnSave` | boolean | `true` | Scan the saved file (incremental) on save. |
| `saropaScanner.scanOnSaveDebounceMs` | number | `800` | Debounce in milliseconds for scan-on-save. |
| `saropaScanner.changedSince` | string | `""` | If set, workspace scans use --changed-since <ref>. |
| `saropaScanner.maxFiles` | number | `20000` | Maximum number of Dart files indexed by the extension for previews (protects very large workspaces). |
| `saropaScanner.maxFindings` | number | `5000` | Maximum findings published to the Problems panel; the Report screen still lists them. |
| `saropaScanner.minFreeMemoryMb` | number | `256` | Skip scan-on-save when free memory is below this many MB. 0 disables the guard. |

Large-workspace safeguards: file listing and Problems output are capped, scan-on-save is debounced and backs off under memory pressure, and the CLI is always spawned asynchronously.

## API for other extensions

`activate()` returns a `ScannerApi` (`src/api/api-types.ts`, `apiVersion: 1`): `getVersion()`, `getFindings(filter?)`, `getSummary()`, `runScan({file?})` (resolves false if it failed, was cancelled or the workspace is untrusted) and `onDidChange`. Plain readonly data only; changes are additive within a version.

```ts
const api = vscode.extensions.getExtension<ScannerApi>('saropa.saropa-dart-scanner')?.exports;
if (api?.apiVersion === 1) { await api.runScan(); api.getFindings({ fixableOnly: true }); }
```

Stable deep-link command ids: `saropaScanner.revealFinding {id}`, `saropaScanner.fixFinding {id}`, `saropaScanner.scanFile {uri | relative path}`, `saropaScanner.openReport`. Finding ids come from `getFindings()`.

## Troubleshooting

- **Nothing happens / "scanning is disabled"**: trust the workspace (Manage Workspace Trust).
- **Scan fails to start**: run "Saropa Scanner: Doctor". Check `saropaScanner.scannerPath` points at the scanner package and `dart pub get` was run there; check the output channel and "Show Run Log" (`.saropa_scan/run.log`).
- **Settings in the workspace are ignored**: `command` and `scannerPath` only work from user settings.
- **View is missing**: it appears only in workspaces containing a `pubspec.yaml`.
- **Too few findings**: lower `minConfidence`; tests, examples and tooling are reported as low priority by default (`lowPriority.mode`).
- **Slow in a huge workspace**: lower `jobs`/`maxFiles`, add excludes, or set `changedSince` to a git ref.

## Development

```bash
npm install
npm run compile   # verify-nls + type-check + esbuild bundle to dist/
npm test          # vitest, pure logic; no Dart needed
npm run lint
npm run vsix      # package a .vsix
```

Press F5 in VS Code with this folder open to launch an Extension Development Host (not yet done for this release; see Status).
