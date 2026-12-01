# Saropa Dart Utils Scanner (VS Code)

Surfaces `saropa_scan` findings (code that duplicates `saropa_dart_utils`, and repeated code that should become a util) in VS Code.

- Problems panel: one diagnostic per finding (`source: saropa_scan`, `code: <ruleId>`, related occurrences as related information).
- Quick fixes: "Replace with ...", "Replace all <rule> in file", "Replace all <rule> in workspace (safe only)", "Ignore <rule> here" (inserts `// saropa_scan:ignore <ruleId>`). Imports from `fix.addImports` are added; if the CLI did not place them, the extension inserts them after the last import / library directive / leading comments.
- Views: "Findings by Rule" and "Duplicate Clusters" (Saropa Scan activity bar, plus a collapsed Explorer view).
- Status bar: finding count and scan progress. Scan-on-save is debounced and scans only the saved file.
- Commands: Scan Workspace, Scan File, Fix All Safe, Open HTML Report, Show Run Log, Refresh Catalog, Cancel Running Scan.
- Logs: reads/writes `.saropa_scan/` (`run.log`, `last_run.json`, `history/`, `report.html`).

## Settings
`saropaScan.command` (default `dart run saropa_scan:saropa_scan`), `scannerPath` (cwd for the command, e.g. `tool/scanner`), `minConfidence`, `safetyLevel`, `exclude`, `scanOnSave`, `scanOnSaveDebounceMs`, `changedSince`.

## Development
```
npm install
npm run compile
npm test        # vitest, pure logic; no Dart needed (CLI is behind the ScannerClient interface)
npm run lint
```
Press F5 in VS Code with this folder open to launch an Extension Development Host.
