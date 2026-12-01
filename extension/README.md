# Saropa Utils (VS Code)

The companion extension for the [`saropa_dart_utils`](https://pub.dev/packages/saropa_dart_utils) package. It finds where your code could use `saropa_dart_utils` and repeated code worth extracting, and it is useful with or without the package installed. Extension id: `saropa.saropa-utils` (version 0.2.0). Commands, views and settings use the `saropaUtils.` prefix (renamed from `saropaScanner.`, see Migration). It runs the `saropa_scan` command line scanner for you.

Two peer results, both first-class:

- **saropa_dart_utils opportunities**: hand-written code that a package member replaces ("`nullIfEmpty` - 14 places"), with one-click quick fixes.
- **Repeated code**: near-identical code inside your own project that should become one shared function. Works even when `saropa_dart_utils` is not a dependency; the extension then offers to add it.

## Status

Pre-release, not published to the Marketplace. The extension compiles, type-checks and has unit tests for its pure logic (`npm test`, no Dart needed, plus an opt-in test against the real CLI). It has run **once** in a real VS Code 1.105.1 Extension Host (through `code-server` driven by headless Chromium, see `test-host/README.md`), in a trusted and an untrusted workspace, against a compiled `saropa_scan`: activation, commands, scan to Problems, tree, status bar, quick fix, report tab, version nudge toast and trust gating passed. That run found an activation-order crash that unit tests could not see; it is fixed in the current code. Not yet verified:

- The Electron desktop app (the run used the web workbench with the real Extension Host), Windows and macOS, a real Dart-Code installation (a fixture stood in for the `dart` language id), remote/SSH hosts, scan-on-save under load, and the pub.dev lookup.
- The download flow has not been tried against a real release; the release pipeline (`plans/scanner/RELEASE_PIPELINE.md`) has not run, so there are no bundled platform binaries or manifest yet.

Known limitations:

- Virtual workspaces are not supported (the scanner runs a local process on files on disk).
- Untrusted workspaces are supported only in a limited way (see Workspace trust).
- It activates only when the workspace contains a `pubspec.yaml` (root or one folder down).
- Quick fixes need the Dart language to be registered (the Dart extension); without it the code actions do not apply.

## Features

- **Findings view**: one "Saropa Utils" view in the Explorer with two peer top-level groups, both expanded when they have results: "saropa_dart_utils opportunities" first, "Repeated code" second. "Group Findings By..." (util member, rule, folder, kind) applies to both; the choice is remembered per workspace. An empty view offers both commands.
- **Commands**: "Find opportunities to use saropa_dart_utils" is first in the palette; "Find repeated code" is its peer; "Scan Workspace (both)" runs both.
- **Status bar**: headline with both counts, for example `12 utils · 5 repeated`; the tooltip shows the CLI in use and the package version line. It shows a waiting hint while a save-triggered scan yields to a busy machine.
- **Problems panel**: one diagnostic per finding (`source: saropa_scan`, `code: <ruleId>`), capped by `saropaUtils.maxFindings`.
- **Quick fixes**: "Replace with ...", "Replace all <rule> in file", "Replace all <rule> in workspace (safe only)", "Ignore <rule> here". When a finding says its util needs a newer `saropa_dart_utils` than installed, the fix is "Upgrade package then replace" (runs the upgrade, then applies the fix). The scanner is expected to provide the requirement as `requiresVersion` (also read: `minUtilVersion`, `sinceVersion`, `needsUpgrade.minVersion`); without it nothing is marked.
- **Report screen**: headline "N opportunities to use saropa_dart_utils", a `saropa_dart_utils <version> (catalog built for <version>)` line, the scanner in use and its version; section 1 opportunities by util and location, section 2 repeated-code clusters, then breakdowns, adoption trend and JSON/Markdown/CSV export.
- **Version sync** (below), **Doctor**, **Explain This Finding**, **Add to Exclude List**, `.saropa_scan/` logs.
- **Scan on save**: scans only the saved file with the fast utils scan (catalog and library match). Repeated-code analysis is whole-project, so it is not run on save purely for cost; `saropaUtils.scanOnSave.includeRepeatedCode` turns it on.

## Version sync

The extension reads every `pubspec.yaml` (and the nearest `pubspec.lock`) under the workspace, including pub workspaces and melos layouts, and records per package whether `saropa_dart_utils` is a dependency, from where (hosted, path, git, dev dependency, override) and which version is resolved. It compares that with the version the scanner catalog was built for (`saropa_scan doctor --json`, check `versions`, field `catalogTarget`).

- It can show one notification, at most once per session per workspace, only in a trusted workspace:
  - **Add saropa_dart_utils** when it is absent but findings suggest it. Runs `dart pub add saropa_dart_utils` (or `flutter pub add ...` when the pubspec depends on Flutter).
  - **Upgrade to <version>** when the resolved version is older than the catalog target (or, if you opt in, the latest on pub.dev). Runs `dart|flutter pub upgrade saropa_dart_utils` (with `--major-versions` when the constraint does not admit the target). Path dependencies are never nudged.
  - **Not now** (quiet for 24 hours) and **Don't ask again for this workspace** (stored in workspaceState).
- Nothing runs silently: every action opens a modal showing the exact command and folder, then runs it as a visible task terminal. With several pubspecs you choose which one.
- No network call by default. `saropaUtils.versionCheck.pubDev` (off, user-level) allows one cached request per day to `pub.dev` for the latest version; it never blocks, sends nothing about you, and failures are cached too.
- Commands: Check saropa_dart_utils Version, Add saropa_dart_utils to a Package, Upgrade saropa_dart_utils. The API has `getUtilsVersionInfo()`.

## The scanner and being a good neighbour

The extension runs the `saropa_scan` CLI; it does not scan itself. It finds the CLI in this order: `saropaUtils.cli.path`, the binary bundled in the platform VSIX (`bin/<platform>-<arch>/`), `saropa_scan` on PATH, a previously downloaded copy, an on-demand download, and finally `dart run` (with a warning). The download asks once and shows the URL, size and SHA-256 from the release manifest (`saropa_scan-manifest.json`, pinned to the bundled `scannerVersion` tag); the file is verified against that SHA-256 before it is ever run, and a mismatch deletes it. Declining falls back to the Dart source and is remembered ("Download Scanner CLI" asks again). The scanner version is compared with the range derived from `scannerVersion` in `package.json`, and a warning appears if it is outside it.

- **One scan at a time per window** (not configurable, because two concurrent scans only compete for CPU and the cache and make a loaded machine, for example one running Saropa Lints, slower): save-triggered scans cancel the running one; explicit commands queue behind it. Across windows the CLI's own lock decides.
- **Polite mode** (`saropaUtils.politeMode`, default on): scans pass `--priority low --jobs auto --lock wait` when the installed CLI supports them (probed once with `--help`; unknown flags are omitted). Exit code 75 means another scan holds the lock: the extension shows "Another scan is already running (waiting...)" and retries with a growing delay (2 s up to 30 s, about 10 minutes at most), never in a tight loop.
- **Busy machine**: before a save-triggered scan it checks the 1-minute load (above 70% of cores, or 50% while the Saropa Lints extension is active) and free memory (`saropaUtils.minFreeMemoryMb`). If busy, the scan waits, with a status-bar hint, and runs when the machine settles. Explicit commands always run (at low priority). Load average is not available on Windows, where only the memory check applies.
- No scanner process stays alive when idle. On cancel, window close or deactivate the child and its process group are killed (`taskkill /T` on Windows). If the extension host itself crashes a child could outlive it; the CLI lock keeps that harmless.

## Requirements

- VS Code 1.85 or newer.
- The `saropa_scan` CLI: bundled in platform VSIXes, or downloaded on first use, or built from a checkout of `saropa_dart_utils` (needs the Dart SDK; not published to pub.dev):

```bash
cd tool/scanner
dart pub get
dart run saropa_scan:saropa_scan --help   # sanity check
```

Then point the extension at it. Open Settings and set `saropaUtils.scannerPath` to the scanner package folder (for example `tool/scanner`; relative paths resolve against the workspace folder). `saropaUtils.command` (default `dart run saropa_scan:saropa_scan`) is run with that folder as working directory. To use a compiled binary instead (`dart compile exe bin/saropa_scan.dart -o saropa_scan`, see `tool/scanner/docs/USER_GUIDE.md` for catalog notes), set `saropaUtils.command` to the binary path.

## Migration from "Saropa Dart Scanner" (`saropaScanner.*`)

Commands, views, context keys and settings were renamed to `saropaUtils.*`. Settings under the old prefix are still read as a fallback (only when the new key was never set, and for machine-scoped keys only from user settings), so existing configuration keeps working; save a setting once under the new name to migrate it. Whether VS Code returns values for a no-longer-contributed prefix has not been tried in a live host. The old command ids are not kept as aliases.

## Workspace trust

Scanning runs an external command, so the extension declares limited support for untrusted workspaces: scanning is disabled until you trust the folder, and a prompt offers "Manage Workspace Trust". `saropaUtils.command`, `scannerPath`, `cli.path`, `changedSince` and `fix.git/commitPer/comment` (everything that becomes a process or a command line argument) are machine-scoped and restricted; `changedSince` is also validated as a plain git ref (no leading `-`) and passed as `--changed-since=<ref>`, and exclude globs as `--exclude=<glob>`, so a workspace's `.vscode/settings.json` cannot change them; set them in your user settings. The HTML report also needs a trusted workspace.

## Commands

| Title | Command id |
| --- | --- |
| Find opportunities to use saropa_dart_utils | `saropaUtils.findOpportunities` |
| Find repeated code | `saropaUtils.runDupes` |
| Scan Workspace (both) | `saropaUtils.scanWorkspace` |
| Scan File | `saropaUtils.scanFile` |
| Check saropa_dart_utils Version | `saropaUtils.checkVersions` |
| Add saropa_dart_utils to a Package | `saropaUtils.addPackage` |
| Upgrade saropa_dart_utils | `saropaUtils.upgradePackage` |
| Download Scanner CLI | `saropaUtils.downloadCli` |
| Upgrade Package Then Replace (hidden; takes `{id}`) | `saropaUtils.upgradeThenFix` |
| Fix All Safe | `saropaUtils.fixAllSafe` |
| Open HTML Report | `saropaUtils.openHtmlReport` |
| Show Run Log | `saropaUtils.showRunLog` |
| Refresh Catalog | `saropaUtils.refreshCatalog` |
| Doctor | `saropaUtils.doctor` |
| Explain This Finding | `saropaUtils.explainFinding` |
| Cancel Running Scan | `saropaUtils.cancel` |
| Reveal Finding | `saropaUtils.revealFinding` |
| Open Report Screen | `saropaUtils.openReport` |
| Add to Exclude List | `saropaUtils.excludeAdd` |
| Open Settings | `saropaUtils.openSettings` |
| Group Findings By... | `saropaUtils.groupBy` |
| Edit Exclude List | `saropaUtils.excludeList` |
| Fix Finding | `saropaUtils.fixFinding` |

`revealFinding` and `fixFinding` are hidden from the Command Palette (they take a finding `{id}`); `scanFile` appears for Dart files, in the editor and Explorer context menus.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `saropaUtils.command` | string | `dart run saropa_scan:saropa_scan` | Command used to launch the scanner CLI. Run with the scanner package as working directory unless scannerPath is set. **Machine-scoped.** |
| `saropaUtils.scannerPath` | string | `""` | Directory of the saropa_scan package (e.g. tool/scanner). Relative paths resolve against the workspace folder. Used as cwd for the command; empty means the workspace folder. **Machine-scoped.** |
| `saropaUtils.minConfidence` | number | `0.7` | Minimum finding confidence (0-1). |
| `saropaUtils.safetyLevel` | string (safe, review) | `safe` | Highest fix safety level applied by bulk fixes. |
| `saropaUtils.lowPriority.mode` | string (skip, low, normal) | `low` | How tests, examples and tooling are treated: report separately (low), skip, or treat as normal. |
| `saropaUtils.lowPriority.globs` | array | `["**/test/**", "**/integration_test/**", "**/*_test.dart", "**/example/**", "**/benchmark/**", "**/tool/**"]` | Globs identifying low-priority code (tests, examples). Used to filter the Report screen. |
| `saropaUtils.jobs` | number | `0` | Parallel scan jobs passed as --jobs. 0 lets the scanner choose (cores minus one). |
| `saropaUtils.dupes.complexityWeight` | boolean | `true` | Rank duplicate clusters by code complexity as well as size. Off passes --no-complexity-weight. |
| `saropaUtils.fix.comment` | string (off, brief, full) | `brief` | **Machine-scoped.** Provenance comment the CLI leaves at each fixed site (fix --comment). |
| `saropaUtils.fix.git` | boolean | `false` | **Machine-scoped.** Let the CLI fix command commit applied fixes with provenance trailers. Off passes --no-git. |
| `saropaUtils.fix.commitPer` | string (rule, cluster, run) | `run` | **Machine-scoped.** Commit granularity when saropaUtils.fix.git is on (fix --commit-per). |
| `saropaUtils.exclude` | array | `["**/build/**", "**/.dart_tool/**", "**/*.g.dart"]` | Glob patterns excluded from scanning (passed as --exclude). Use the Explorer context menu "Add to Exclude List" or the "Edit Exclude List" command. |
| `saropaUtils.scanOnSave` | boolean | `true` | Scan the saved file (fast utils scan) on save; skipped or delayed while the machine is busy. |
| `saropaUtils.scanOnSaveDebounceMs` | number | `800` | Debounce in milliseconds for scan-on-save. |
| `saropaUtils.changedSince` | string | `""` | If set, workspace scans use `--changed-since=<ref>`. Only plain git refs are accepted. **Machine-scoped.** |
| `saropaUtils.cli.path` | string | `""` | Absolute path of the `saropa_scan` executable (highest priority). **Machine-scoped.** |
| `saropaUtils.politeMode` | boolean | `true` | Low priority, auto jobs, wait on the CLI lock. |
| `saropaUtils.scanOnSave.includeRepeatedCode` | boolean | `false` | Also run the whole-project repeated-code analysis after a save scan (off only for cost). |
| `saropaUtils.versionNudge.enabled` | boolean | `true` | Show the add/upgrade notification. |
| `saropaUtils.versionCheck.pubDev` | boolean | `false` | Opt in to one cached daily pub.dev lookup for the latest version. **Machine-scoped.** |
| `saropaUtils.maxFiles` | number | `20000` | Maximum number of Dart files indexed by the extension for previews (protects very large workspaces). |
| `saropaUtils.maxFindings` | number | `5000` | Maximum findings published to the Problems panel; the Report screen still lists them. |
| `saropaUtils.minFreeMemoryMb` | number | `256` | Delay scan-on-save while free memory is below this many MB. 0 disables the guard. |

Large-workspace safeguards: file listing and Problems output are capped, scan-on-save is debounced and backs off under memory pressure, and the CLI is always spawned asynchronously.

## API for other extensions

`activate()` returns a `ScannerApi` (`src/api/api-types.ts`, `apiVersion: 1`): `getVersion()`, `getFindings(filter?)`, `getSummary()`, `getUtilsVersionInfo()` (pubspec facts, resolved version, catalog target, and the latest version only when the pub.dev lookup is on), `runScan({file?})` (resolves false if it failed, was cancelled or the workspace is untrusted) and `onDidChange`. Each finding may carry `needsUpgrade: { minVersion }` (the util needs a newer `saropa_dart_utils`) and `root` (absolute folder the relative `file` belongs to). Plain readonly data only; changes are additive within a version.

```ts
const api = vscode.extensions.getExtension<ScannerApi>('saropa.saropa-utils')?.exports;
if (api?.apiVersion === 1) { await api.runScan(); api.getFindings({ fixableOnly: true }); }
```

Stable deep-link command ids: `saropaUtils.revealFinding {id}`, `saropaUtils.fixFinding {id}`, `saropaUtils.scanFile {uri | relative path}`, `saropaUtils.openReport`. Finding ids come from `getFindings()`.

## Troubleshooting

- **Nothing happens / "scanning is disabled"**: trust the workspace (Manage Workspace Trust).
- **Scan fails to start**: check the scanner line in the Report (which CLI is used), then run "Saropa Utils: Doctor". Check `saropaUtils.scannerPath` points at the scanner package and `dart pub get` was run there; check the output channel and "Show Run Log" (`.saropa_scan/run.log`).
- **Settings in the workspace are ignored**: `command`, `scannerPath`, `cli.path`, `changedSince` and the `fix.*` options only work from user settings.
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

Tests cover pubspec/lock parsing, version comparison, nudge decisions, pub command building, CLI discovery order, manifest/SHA verification, exit-75 backoff, the scan queue, the busy-machine gate and argument safety. The real-host test is in `test-host/` (see its README); it is not part of `npm test`. Press F5 in VS Code with this folder open to launch an Extension Development Host (not yet done by hand for this release; see Status).
