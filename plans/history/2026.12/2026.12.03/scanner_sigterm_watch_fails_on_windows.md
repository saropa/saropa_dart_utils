Status: Fixed

Saropa Utils failed: saropa_scan failed: Error: SignalException: Failed to listen for SIGTERM, osError: OS Error: The request is not supported, errno = 50



## Resolution

Windows cannot watch SIGTERM, and the refusal arrives as a stream error that escaped the `try` in `runCli`. Signal wiring moved to `tool/scanner/lib/src/signals.dart`. Verified on Windows with a compiled executable driven through the extension's scanner client.

## Finish Report (2026-12-03)

### Defects

- `scan`, `dupes` and `fix` exited 2 on Windows: watching SIGTERM fails there with errno 50, delivered as a stream error that a `try` around `listen()` does not catch.
- The extension's "Refresh Catalog" command failed with `Cannot find the library lib/ directory` whenever the scanner had no `saropa_dart_utils` library source within reach, for example a compiled executable.
- A stop signal sent to `watch` only set a loop flag, so a rescan already running finished first.
- `watch` stopped by SIGTERM exited 130 instead of the documented 143.

### Changes

- `tool/scanner/lib/src/signals.dart`: `watchStopSignals` watches SIGINT only on Windows and SIGINT plus SIGTERM elsewhere, ignoring registration errors. Per-signal subscription lives in the private helper `_listenForStop`.
- `tool/scanner/lib/src/commands/wow_watch.dart`: one `CancelToken` drives the poll loop and both rescan paths (`scanProject` and the per-file scan). Signals and an embedder token cancel it and keep the reason. Findings from an interrupted rescan are not cached. Exit code is 143 for SIGTERM, 130 for SIGINT or any other cancellation, 0 otherwise. The signal source is injectable for tests.
- `tool/scanner/lib/src/commands/wow_support.dart`: `scanProject` accepts an optional `cancel` token that replaces the context token.
- `extension/src/core/scanner-client.ts`, `extension/src/commands.ts`: the refusal is reported as a notice (`CATALOG_NOT_REGENERATED`) that states only that nothing was regenerated and the loaded catalog stays in use, followed by the catalog summary in the output channel. The notification strings pass through `vscode.l10n.t`.
- Brace lints (`curly_braces_in_flow_control_structures`) cleared in the touched Dart sources.
- Changelogs updated. The scanner README already documented exit codes 130 / 143 and needed no change.

### Verification (Windows host)

- Tests added: `tool/scanner/test/commands_wow/watch_stop_test.dart` (SIGINT and SIGTERM raised during per-file and pooled rescans, plus an embedder token), `tool/scanner/test/cli_core/catalog_refresh_refusal_test.dart` (pins the CLI refusal text and checks it against the client constant), `extension/src/test/catalog-refresh.test.ts` (fake CLI emitting the refusal, and an unrelated failure that still rejects).
- `dart test -P all -j 1` over `signals_test`, `watch_stop_test`, `catalog_refresh_refusal_test`, `pr_watch_test`, `help_test`, `exec_consent_test` and `state_attacks_test`: 86 passed, 10 failed. The failures are in `exec_consent_test` and `state_attacks_test`; the same 10 test names fail on an unmodified checkout of the preceding commit.
- `vitest run` over `catalog-refresh`, `cli-integration` (against a freshly compiled scanner), `security` and `trust-prompt`: 33 passed.
- `npm run check-types`, `eslint` on the touched TypeScript files and `dart analyze` on the touched Dart files: clean.

### Unverified

- Nothing was run inside the VS Code UI; the notification text and output channel behavior are untested there.
- A real SIGTERM on macOS or Linux was not exercised. Signal tests inject the signal.
- No translation bundle was generated. The extension ships no `l10n` bundle; `vscode.l10n.t` returns the English source.

## Hardening and Startup Self-Check (2026-12-03)

### Defects

- The "Refresh Catalog" notice reached `vscode.l10n.t` through a constant, so static string extraction could not collect it.
- The extension accepted only exit codes 0 and 1 from `doctor`, which exits 2 when it reports blockers. The "Doctor" command then failed with the raw JSON report as its error message.
- The `watch` stop tests raised the signal from a zero-length timer, so their outcome depended on scan scheduling order, and none of them reached the worker pool.
- `catalog_refresh_refusal_test.dart` failed when the scanner package stood without the `extension/` folder.

### Changes

- `tool/scanner/lib/src/commands/wow_watch.dart`: `WatchCommand` accepts an optional `fileScanProgress` reporter, null in the CLI, which lets a test observe per-file rescans.
- `tool/scanner/test/commands_wow/watch_stop_test.dart`: the stop signal is raised from a progress hook after the first consumed batch. A 200-file project with 4 jobs covers the pooled path for SIGINT and SIGTERM. The pooled path showed no defect.
- `tool/scanner/test/cli_core/catalog_refresh_refusal_test.dart`: the refusal text test always runs; the comparison with the extension constant is skipped with a reason when `extension/` is absent.
- `extension/src/cli/scanner-notices.ts` holds the localizable catalog and self-check messages as literals. `CATALOG_NOT_REGENERATED` in `core/scanner-client.ts` is now a marker line that `commands.ts` replaces with the localized notice, on screen and in the output channel.
- Startup self-check: `core/self-check.ts` (verdicts and once-per-version rule, no vscode import) and `cli/self-check-startup.ts` (globalState key `saropaUtils.selfCheck.version`, trust gate, retry on trust grant, 120-second limit, cancel on deactivation). It waits on the discovery that activation already started (`CliManager.pending`) and starts none.
- A parsed doctor report counts as a scanner that runs, blockers included. Without a report, `--version` is run; if it answers, the failure is attributed to the project (for example a malformed `saropa_scan.yaml`) and no warning is shown. Cancel, timeout, a busy lock (`ScannerBusyError`) and missing trust leave the version unchecked.
- `cli/scanner-warning.ts`: one warning shape with "Show Log" and "Set Up", used by the self-check and by the existing setup warnings. The self-check shows nothing of its own when a setup warning already appeared in the window.
- `core/scanner-client.ts`: `doctor` returns a printed report whatever the exit code; `version` added. `core/doctor.ts`: `parseDoctor` skips lines printed ahead of the report.
- Root `README.md` and `CHANGELOG.md` updated and copied into `extension/`.

### Verification (Windows host)

- `vitest run` over the whole extension suite with `SAROPA_SCAN_BIN` set to a freshly compiled scanner: 27 files, 256 tests passed. `npm run check-types` clean. `eslint` on the touched TypeScript files clean.
- `dart test -P all -j 1` over `watch_stop_test`, `catalog_refresh_refusal_test` and `signals_test`: 15 passed.
- `dart test -P all -j 1` over `pr_watch_test`, `help_test`, `exec_consent_test` and `state_attacks_test`: 74 passed, 10 failed, in the two suites already recorded above as failing on the preceding commit.
- `dart analyze` and `dart format` on the touched Dart files: clean.
- `vsce package` produced a test VSIX outside the repository. It was not installed or published.

### Unverified

- The self-check was not exercised inside a running VS Code: notification, buttons, trust grant and activation timing are covered only by tests with a mocked `vscode` module.
- First-run `dart run` build output ahead of the doctor report was not reproduced; the tolerance for it is covered by a synthetic test.
- Nothing was run on macOS or Linux.

## Doctor Version Parsing and Refresh Failure Notice (2026-12-03)

### Defects

- `parseDoctorVersions` parsed the whole doctor output, so build notices printed by `dart run` ahead of the report produced no version facts.
- The "Catalog refresh failed" notification was an English template string that never reached `vscode.l10n.t`.

### Changes

- `extension/src/core/doctor.ts`: `parseDoctor` and `parseDoctorVersions` share the private helper `extractDoctorJson`.
- `extension/src/cli/scanner-notices.ts`: `catalogRefreshFailed` passes the error text as the `{0}` placeholder of a literal message; `extension/src/commands.ts` uses it.
- Tests: a build-notice case in `extension/src/test/versions.test.ts`; `extension/src/test/refresh-catalog-command.test.ts` expects the localized failure text and its mock fills placeholders.
- `CHANGELOG.md` updated.

### Verification (Windows host)

- `vitest run versions refresh-catalog-command doctor-exit l10n-literals self-check`: 5 files, 41 tests passed. `npm run check-types` clean. `eslint` on the touched TypeScript files clean.

### Unverified

- Neither change was exercised inside a running VS Code.

## Self-Check Hardening and Copy Diagnostics (2026-12-03)

### Defects

- The self-check stored any failure other than cancel, timeout, busy or missing trust as the final answer for the extension version, so a passing cause (offline `pub get` under `dart run`, antivirus holding a new binary, a refused spawn) was reported as a broken machine and never rechecked.
- Two windows opened together could both run the check and both warn.
- A build consent dialog left unanswered kept the check waiting with no limit.
- Any earlier setup warning suppressed the self-check warning, whatever the cause of the failure.

### Changes

- `extension/src/core/self-check-memory.ts`: success settles a version at once. Failures are counted per version, at least 5 minutes apart, and the third settles it and warns once. A claim in `globalState` (written, then re-read after a random pause of 0.5 to 1.5 seconds) keeps a second window out; it expires after 5 minutes and is released on completion and on deactivation. The settled key is `saropaUtils.selfCheck.settled`.
- `extension/src/core/bounded.ts`: time limits that abandon the wait itself. Waiting for discovery is limited to 10 minutes, each scanner call to 120 seconds; hitting either leaves the version unchecked.
- `extension/src/core/self-check.ts`: a setup warning suppresses the self-check warning only when the failure is a missing scanner package or a missing Dart executable.
- "Copy Diagnostics" on the scanner warnings runs the internal command `saropaUtils.copyScannerDiagnostics` (`cli/copy-diagnostics.ts`, `core/scanner-diagnostics.ts`): warning, underlying failure, a fresh `doctor` run or its error, scanner origin and version, extension version, OS and architecture. The home directory is replaced by `~`. A cancel or time limit still copies what is known. Success and failure are both shown.
- `cli/cli-download-offer.ts` holds the download offer previously inside `cli-manager.ts`, with translatable strings.
- Root `README.md` and `CHANGELOG.md` updated and copied into `extension/`.

### Verification (Windows host, processor load at or near 100 percent from other work)

- `vitest run` over the whole extension suite with `SAROPA_SCAN_BIN` set to the compiled scanner: 30 files, 293 tests passed. The real-binary suite in `cli-integration.test.ts` carries a 120-second limit per test: under load a single `doctor` run took 14 seconds when timed directly, and several tests exceeded the 5-second default.
- `npm run check-types` clean. `eslint` on the touched TypeScript files clean.
- `vsce package` produced a test VSIX outside the repository. It was not installed or published.

### Unverified

- Nothing was exercised inside a running VS Code: notification buttons, clipboard, progress cancel, and `globalState` propagation between two real windows are covered only by a mocked `vscode` module.
- Nothing was run on macOS or Linux.

## Redaction, Setup Verification and Warning Actions (2026-12-03)

### Defects

- Home directory redaction missed percent-encoded names, for example `C:\Users\José` written as `file:///C:/Users/Jos%C3%A9/`, and matched lowercase hex separators only where letter case was ignored.
- The self-check cut failure text to 2000 characters before redaction, so a cut inside a home path left a fragment in the copied diagnostics.
- "Set Up" could not repair a scanner binary that existed but did not run, and then named it as the scanner in use.
- An action on a scanner warning that threw had no visible outcome.
- `doctor` exiting 1 without a parseable report counted as success and dropped stderr.
- Cancelling "Copy Diagnostics" had no effect while scanner discovery was pending.

### Changes

- `extension/src/core/scanner-diagnostics.ts`: each character of the home path other than an ASCII letter or digit also matches its percent-encoded UTF-8 bytes, hex digits in either case; where letter case is ignored, the encodings of both cases match. Encoded separators and drive colons accept either hex case.
- `extension/src/core/self-check.ts`: the failure detail stays whole; only the log copy is cut.
- `extension/src/cli/cli-verify.ts`: "Set Up Scanner" launches `--version` on the resolved binary, with a 60-second limit. A failure shows a warning naming the remedy for that origin, with "Show Log" and "Copy Diagnostics". In an untrusted workspace nothing is launched.
- `extension/src/cli/scanner-warning.ts`: a failing action shows a localized error naming the button.
- `extension/src/core/scanner-client.ts`: any non-zero `doctor` exit without a report throws. Process handling moved to `extension/src/core/scanner-spawn.ts`.
- `extension/src/cli/copy-diagnostics.ts`: the discovery wait ends on a cancel or its deadline.
- Root `README.md` and `CHANGELOG.md` updated and copied into `extension/`.

### Verification (Windows host)

- `vitest run` over the whole extension suite with `SAROPA_SCAN_BIN=D:\tmp\saropa_scan_sc.exe`: 32 files, 316 tests passed.
- `npm run check-types` clean. `eslint` on the touched TypeScript files clean.
- `vsce package` produced a test VSIX outside the repository. It was not installed or published.

### Unverified

- Nothing was exercised inside a running VS Code: the verification progress notification, the new warnings, button errors and progress cancel are covered only by tests with a mocked `vscode` module.
- The `dart run` fallback is not launched by the setup check.
- Home paths in a different Unicode normalization form from the one the operating system reports are not matched.
- Nothing was run on macOS or Linux.

## Redaction Breadth, Window Lock, Hang Counting and Setup Verification (2026-12-03)

### Defects

- "Copy Diagnostics" replaced only the home directory as the operating system spells it. The bare account name, a link target of the home, the other Unicode normalization form, Windows 8.3 short names and secrets in scanner output reached the clipboard.
- The claim that keeps a second window out of the self-check was written to `globalState` and re-read after a pause, which is not atomic.
- A self-check call that ran into its time limit left the version unchecked, so a scanner that always hangs never produced a warning.
- "Set Up Scanner" did not launch the `dart run` fallback.
- After a build whose binary does not run, "scanner is set up" appeared ahead of the failure warning.

### Changes

- `extension/src/core/redact-paths.ts`: the home directory and its aliases are matched in composed and decomposed forms, percent-encoded, and on Windows with a derived 8.3 short name for the account folder; longest spelling first.
- `extension/src/core/redact-user.ts`: account names become `<user>`. Names under 3 characters and a list of ordinary words are kept; 3-character names are replaced only as a path segment.
- `extension/src/core/redact-secrets.ts`: private key blocks, prefixed token formats, JSON Web Tokens, URL user parts, authorization and bearer values, credential flags and `key=value` pairs become `<redacted>`.
- `extension/src/core/scanner-diagnostics.ts`: order is home directory, secrets, account names, applied before and after clipping.
- `extension/src/cli/user-identity.ts`: collects the environment and account-record homes, their real paths, the short home found in `TEMP`/`TMP`, the account name and the folder names.
- `extension/src/core/claim-lock.ts`: numbered claim files per extension version in extension storage, created with the exclusive `wx` flag. A claim older than 5 minutes by file time is passed over by creating the next number. Release is synchronous and removes only a file holding the releasing window's own id. `self-check-memory.ts` no longer stores a claim.
- `extension/src/core/bounded.ts`: `within` raises `TimeLimitError`, distinct from a cancel. The self-check counts it under the existing three-attempt rule; a limit reached while scanner discovery was restarted is not counted. A discovery wait that times out stays uncounted.
- `extension/src/cli/cli-verify-fallback.ts`: "Set Up Scanner" checks the `dart run` fallback with `--version`, after a modal question naming command and folder, with a 5-minute limit and a cancel button. Untrusted workspaces are not asked.
- `extension/src/cli/cli-build-offer.ts` holds the build offer previously inside `cli-manager.ts`; the "set up" message follows a successful launch of the new binary, and "Set Up Scanner" neither launches nor warns a second time. The launch check is in `cli-verify-launch.ts`, its failure report in `cli-verify-report.ts`; `core/fallback-command.ts` resolves the fallback command and folder.
- Root `README.md` and `CHANGELOG.md` updated and copied into `extension/`.

### Verification (Windows host)

- `vitest run` over the whole extension suite with `SAROPA_SCAN_BIN=D:\tmp\saropa_scan_sc.exe`: 34 files, 371 tests passed. `claim-lock.test.ts` races six separate processes, with and without a stale claim.
- The fallback check was run outside VS Code against the real `dart run saropa_scan:saropa_scan --version` in `tool/scanner`: it passed.
- `npm run check-types` clean. `eslint` on the touched TypeScript files clean.
- `vsce package` produced `D:\tmp\saropa-utils-selfcheck-test.vsix`. It was not installed or published.

### Unverified

- Nothing was exercised inside a running VS Code, including the modal question, the progress cancel button and two real windows.
- Propagation of `globalState` (settled answer, failure count) from one window to another that takes the claim afterwards.
- 8.3 short names were derived by rule and not compared with names generated by NTFS. Link resolution was tested with a Windows junction only.
- Secret matching is by pattern; a secret without a recognized prefix, key or position is not detected.
- Nothing was run on macOS or Linux.

## Quoted Secrets, Rejected Builds, Download Failures and Path Boundaries (2026-12-03)

### Defects

- Quoted values after credential flags (`--password "x"`, `--token 'y'`) were not redacted.
- Setup that ended on a build or download resolution without an executable advised deleting the folder `.`.
- Scanner stdout and stderr were decoded chunk by chunk, which corrupted a multi-byte character split between chunks.
- A download requested by the user failed with a log line only.
- The untrusted-workspace "cannot be set up" warning offered "Set Up", which could only repeat it.
- A newly built binary that failed its launch check stayed the active scanner, in the same window and in later ones.
- The home directory was replaced wherever its spelling occurred, so a home of `/root` rewrote `/srv/app/root/lib`.
- The default `dart run` command was written out in three source files.

### Changes

- `extension/src/core/redact-secrets.ts`: double- and single-quoted flag values are replaced inside their quotes, also when the closing quote is missing.
- `extension/src/cli/cli-verify.ts`: a resolution without an executable shows its own warning, launches nothing and gives no deletion advice.
- `extension/src/core/scanner-spawn.ts`: both streams use `setEncoding('utf8')`.
- `extension/src/cli/cli-download-offer.ts`: a failure after "Set Up Scanner" or "Download scanner", a missing manifest included, shows a localized warning with "Show Log" and "Copy Diagnostics". An unasked download is only logged.
- `extension/src/cli/scanner-warning.ts`: `warnUntrusted` offers "Manage Workspace Trust" in place of "Set Up".
- `extension/src/cli/cli-discovery-deps.ts` (new, holding discovery inputs previously in `cli-manager.ts`): a binary that fails its launch check is stored by path in `globalState` (`saropaUtils.cli.buildRejectedExe`). Discovery then skips it and does not rebuild, and moves on to the download or the `dart run` fallback. "Set Up Scanner" launches it once more, clears the entry when it runs, and rebuilds when its folder has been deleted. The file itself is not removed.
- `extension/src/core/redact-paths.ts`: a home path must start at a boundary. Encoded punctuation, JSON `\n`, `\r` and `\t` escapes, terminal color codes and a URL host count as boundaries.
- `DEFAULT_SCAN_COMMAND` in `extension/src/core/ids.ts` replaces the repeated literal.
- `self-check.test.ts` and `cli-manager.test.ts` are split into files under 200 lines with shared helpers in `extension/src/test/helpers/`. All 61 earlier test names are present. Two expectations changed with the behavior: the untrusted warning buttons, and Set Up after an unrunnable build, which now reaches the fallback consent question. Two `scanner-diagnostics.test.ts` inputs gained a space ahead of the home path.
- `CHANGELOG.md` updated and copied into `extension/`.

### Verification (Windows host)

- `vitest run` over the whole extension suite with `SAROPA_SCAN_BIN=D:\tmp\saropa_scan_sc.exe`: 44 files, 407 tests passed (before these changes: 34 files, 371 tests).
- `npm run check-types` and `npm run verify:nls` clean. `eslint` on the changed and new TypeScript files clean.
- `vsce package` produced `D:\tmp\saropa-utils-selfcheck-test.vsix`. It was not installed or published.

### Unverified

- Nothing was exercised inside a running VS Code, including the trust button and rejection state shared between two real windows.
- A launch check that fails for a passing reason (antivirus holding a new binary beyond 60 seconds) rejects the binary until "Set Up Scanner" runs or the bundled source changes.
- A later window that skips a rejected binary writes a log line and shows no notification.
- A home path glued to preceding text, as in `-I/root/include`, is not replaced by `~`.
- The untrusted warning raised when setup finds a binary it may not launch offers "Show Log" and "Copy Diagnostics" without a trust button.
- Build output and `--version` probes outside `scanner-spawn.ts` still decode chunk by chunk.
- Nothing was run on macOS or Linux.
