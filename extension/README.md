# Saropa Dart Utils Scanner (VS Code)

Surfaces `saropa_scan` findings (code that duplicates `saropa_dart_utils`, and repeated code that should become a util) in VS Code.

- Problems panel: one diagnostic per finding (`source: saropa_scan`, `code: <ruleId>`, related occurrences as related information).
- Quick fixes: "Replace with ...", "Replace all <rule> in file", "Replace all <rule> in workspace (safe only)", "Ignore <rule> here" (inserts `// saropa_scan:ignore <ruleId>`). Imports from `fix.addImports` are added; if the CLI did not place them, the extension inserts them after the last import / library directive / leading comments.
- Views: "Findings by Rule" and "Duplicate Clusters" (Saropa Scan activity bar, plus a collapsed Explorer view).
- Status bar: finding count and scan progress. Scan-on-save is debounced and scans only the saved file.
- Commands: palette group "Saropa Scanner" (prefix `saropaScanner.`).
- Logs: reads/writes `.saropa_scan/` (`run.log`, `last_run.json`, `history/`, `report.html`).

## Screens (editor-tab webviews)
- **Settings** (`Saropa Scanner: Open Settings Screen`): min confidence, safety level, low-priority mode and globs, jobs, scan-on-save, and the exclude list (add/remove, glob validation, live match count). Explorer right-click "Add to Exclude List" works on files and folders; it also runs `saropa_scan exclude add` to mirror into `saropa_scan.yaml`.
- **Run** (`Open Run Screen`): start/cancel scan, fix, dupes with live phase, done/total, current file, ETA and cache hits from the CLI's stderr `--progress jsonl` events. A cancellable notification and status-bar item mirror it.
- **Report** (`Open Report Screen`): summary cards, findings by rule/folder/kind, severity and low-priority filters, click-through, duplicate clusters with the suggested util, adoption trend from `.saropa_scan/history`, export to JSON/Markdown/CSV in `.saropa_scan/exports/`.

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
