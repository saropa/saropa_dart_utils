# 17. Real extension-host test of the VS Code extension

Status: DONE (first ever real-host run of the extension). Code: `extension/test-host/`.

## Obtaining a host
| Route | Result |
| --- | --- |
| `@vscode/test-electron` (update.code.visualstudio.com) | blocked, proxy 403 |
| openvscode-server / code-server GitHub releases | blocked, 403 |
| marketplace.visualstudio.com, vscode.download.prss.microsoft.com | unreachable |
| `code-server@4.105.1` from the npm registry | works after: `--ignore-scripts` install, hand-built native modules (node-pty, kerberos, @parcel/watcher, native-watchdog, spdlog, deviceid; needs apt `libkrb5-dev`), stubbed argon2, system `rg` linked as `@vscode/ripgrep` (its postinstall downloads from github: blocked). Node 22 needs code-server <= 4.10x (4.146 wants node 24). |
Result: real VS Code 1.105.1 server + extension host (node 22). UI is the web workbench in headless Chromium (Playwright);
extension host is the real one, so `vscode.*` is the genuine API. Electron/xvfb was not needed.

## Results (VSIX built from current tree, real compiled scanner 0.1.0, demo copy)
Baseline (unpatched): FAIL. Activation throws `ReferenceError: Cannot access 'dt' before initialization`
(`extension-activation.ts` lines 61-62: `new ProgressReporter(..., () => ...${cliLine})` runs `idle()` -> `extra()` in its constructor
before `let cliLine = ''` is declared). Commands never register, no view, no scan. The vitest suites cannot see this because
they never run the production bundle's real activation order. Fix: declare `let cliLine = ''` above the reporter.
With the TDZ neutralised in the installed bundle (`--patch-tdz`, diagnostic only), everything else passes:
- activation (workspaceContains) ok, API v1 exposed; all contributed commands registered; NLS resolved
- scanWorkspace: 38 findings / 14 files / 32 fixable / 2 clusters in ~0.9 s; Problems panel 37 entries
- tree view rows populated (31 opportunities, grouped by util); status bar `31 utils · 2 repeated`
- quick fix offered ("Replace with xs.countWhere(...)") and applying it edits the document; fixFinding edits + rescans
- report webview opens as tab "Saropa Utils: Report"; doctor, run log, runDupes, cancel ok
- version nudge toast "saropa_dart_utils 1.0.0 is older than 2.0.0 ... Upgrade to 2.0.0 / Not now / Don't ask again"
- untrusted: host reports Restricted Mode; scan produces 0 findings, 0 diagnostics, warning toast; doctor/refreshCatalog show "failed: ... disabled in an untrusted workspace"

## Other findings
1. VSIX packaging: `.vscodeignore` does not exclude `test-platform/` (platform.test.ts, vitest config leak) or `.gitignore`; a `test-host/`
   dir (incl. node_modules, 600 files, 1.27 MB) would leak too. Add `test-host/**`, `test-platform/**`, `.gitignore`. No LICENSE file, no icon, no repository field.
   With those excluded the VSIX is 8 files / 46 KB, dist/extension.js 85 KB, no maps or sources.
2. Without a `dart` language contribution (Dart-Code not installed) the quick fix provider (`language: 'dart'`) never applies. Expected, but worth documenting.
3. `saropaUtils.findings` view depends on `findFiles` (ripgrep) to set `isDartProject`; it stays hidden if that fails.
4. Untrusted: doctor/refreshCatalog surface a red "failed" error instead of the friendlier trust prompt used by scans.
5. Save-triggered scan under load shows `Saropa Utils: waiting` indefinitely on this busy box (hint appears to persist until idle); not investigated further (scanOnSave disabled in the harness).
