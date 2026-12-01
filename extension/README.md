# Saropa Dart Scanner (VS Code)

Extension id: `saropa.saropa-dart-scanner` (suite pattern `saropa.saropa-<tool>`). Commands, views and settings use the `saropaScanner.` prefix.

Surfaces `saropa_scan` findings (code that duplicates `saropa_dart_utils`, and repeated code that should become a util) in VS Code.

- Problems panel: one diagnostic per finding (`source: saropa_scan`, `code: <ruleId>`, related occurrences as related information).
- Quick fixes: "Replace with ...", "Replace all <rule> in file", "Replace all <rule> in workspace (safe only)", "Ignore <rule> here" (inserts `// saropa_scan:ignore <ruleId>`). Imports from `fix.addImports` are added; if the CLI did not place them, the extension inserts them after the last import / library directive / leading comments.
- One view, "Saropa Scanner", in the Explorer (collapsed; no activity-bar container). Use "Group Findings By..." in its title bar to switch between rule, folder, kind and duplicate cluster; the choice is remembered per workspace.
- Status bar: transient. Shown while a run is active (percent) and while findings exist (count); hidden when the workspace is clean. Click opens the Report. Scan-on-save is debounced and scans only the saved file.
- Progress: a cancellable notification (`withProgress`) fed by the CLI's `--progress jsonl` events.
- Commands: palette group "Saropa Scanner" (prefix `saropaScanner.`).
- Logs: reads/writes `.saropa_scan/` (`run.log`, `last_run.json`, `history/`, `report.html`).

## Screens, settings and excludes
- **Report** (`Open Report Screen`): summary cards, findings by rule/folder/kind, severity and low-priority filters, click-through, duplicate clusters with the suggested util, adoption trend from `.saropa_scan/history`, export to JSON/Markdown/CSV in `.saropa_scan/exports/`.
- **Settings**: `Saropa Scanner: Open Settings` opens the VS Code settings filtered to this extension. The former Settings and Run (Execution) screens are gone; the Settings screen code in `src/config-screen/` is frozen (not wired to any command or menu).
- **Exclude list**: Explorer right-click "Add to Exclude List" (files and folders; also runs `saropa_scan exclude add` to mirror into `saropa_scan.yaml`), and `Saropa Scanner: Edit Exclude List` to remove entries.

## API for other extensions
`activate()` returns a `ScannerApi` (`src/api/api-types.ts`, `apiVersion: 1`): `getVersion()`, `getFindings(filter?)`, `getSummary()`, `runScan({file?})`, `onDidChange`. Plain readonly data only; changes are additive within a version.
```ts
const api = vscode.extensions.getExtension<ScannerApi>('saropa.saropa-dart-scanner')?.exports;
if (api?.apiVersion === 1) { await api.runScan(); api.getFindings({ fixableOnly: true }); }
```
Stable deep-link command ids (never renamed): `saropaScanner.revealFinding {id}`, `saropaScanner.fixFinding {id}`, `saropaScanner.scanFile {uri | relative path}`, `saropaScanner.openReport`. Finding ids come from `getFindings()`. There is no lints/envelope join yet.

## Settings
All keys use the `saropaScanner.` prefix: `command`, `scannerPath`, `minConfidence`, `safetyLevel`, `lowPriority.mode`, `lowPriority.globs`, `jobs`, `exclude`, `scanOnSave`, `scanOnSaveDebounceMs`, `changedSince`, `maxFiles`, `maxFindings`, `minFreeMemoryMb`.
Large-workspace safeguards: file listing and Problems output are capped, scan-on-save is debounced, never preempts a workspace run and backs off under memory pressure, and starting a new run cancels the previous one. The CLI is always spawned asynchronously.

## Development
```
npm install
npm run compile   # verify-nls + type-check + esbuild bundle to dist/
npm test        # vitest, pure logic; no Dart needed (CLI is behind the ScannerClient interface)
npm run lint
```
Press F5 in VS Code with this folder open to launch an Extension Development Host.
