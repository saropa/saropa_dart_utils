# test-host: real VS Code extension-host tests

The extension's unit tests (vitest) mock `vscode`. This directory runs the PACKAGED VSIX in a genuine VS Code
extension host (VS Code 1.105.1 via `code-server`, node 22) against the real compiled `saropa_scan` binary.
Nothing here ships (add `test-host/**` to `.vscodeignore`, see Findings; `vscodeignore.test` is a ready ignore file).

## Why code-server
`@vscode/test-electron` needs update.code.visualstudio.com, `openvscode-server`/`code-server` GitHub releases need github.com:
all return 403 from the egress proxy. The npm registry is reachable and the npm package `code-server` embeds the real
workbench and extension host, so `setup-host.mjs` installs that. The ext host is real; the UI is the web workbench driven by
headless Chromium (Playwright), which is also what boots the host and gives DOM checks (status bar, toasts, tree rows) and screenshots.
No xvfb/Electron needed.

## Run
```
export HOSTTEST_SCRATCH=/some/dir
node setup-host.mjs                         # once: code-server + native modules + ripgrep
(cd tool/scanner && dart pub get && dart compile exe bin/saropa_scan.dart -o $HOSTTEST_SCRATCH/bin/saropa_scan)
(cd extension && npx @vscode/vsce package --no-dependencies --allow-missing-repository --skip-license \
   --ignoreFile test-host/vscodeignore.test -o $HOSTTEST_SCRATCH/saropa.vsix)
node check-vsix.mjs $HOSTTEST_SCRATCH/saropa.vsix      # packaging audit
node run.mjs                                # trusted workspace: contributions + scan flow
node run.mjs --untrusted                    # Restricted Mode: scan gating
```
`npm install` here first (mocha). Env: `HOSTTEST_CODE_SERVER`, `HOSTTEST_SCAN_BIN`, `HOSTTEST_VSIX`/`--vsix`, `HOSTTEST_CHROMIUM`.
Exit code is non-zero on any failure. Screenshots and `summary.json` land in `$HOSTTEST_SCRATCH/run-{trusted,untrusted}/`.
`--patch-tdz` is a diagnostic aid that neutralises the activation crash below so later scenarios can run; never use it for a gate.

## How it works
`runner-ext/` is a tiny extension (activates on startup) that runs `tests/*.test.js` with mocha INSIDE the host and writes JSON.
`dart-lang-ext/` is a fixture standing in for Dart-Code, which is what registers the `dart` language id (the extension's code
action provider selects `language: 'dart'`). `run.mjs` copies the demo project to a temp dir (with an old hosted
`saropa_dart_utils` + lockfile to trigger the nudge), sets `saropaUtils.cli.path` in User settings, installs the VSIX, opens the page.

## Coverage
Real host: install by VSIX, activation, command registration vs package.json, NLS resolution, scan -> store -> Problems,
tree rows (DOM), quick-fix code action + applyEdit changes the document, fixFinding, report webview tab, status bar text (DOM),
version nudge toast (DOM), doctor, run log, trust gating (Restricted Mode), screenshots.
Not covered: Electron desktop shell, real Dart-Code interplay, Windows/macOS, scan-on-save under load, CLI download flow,
the pub.dev check (disabled), keyboard/menu contributions (only commands are invoked, not menus), remote/SSH hosts.
