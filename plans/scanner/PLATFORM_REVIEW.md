# Platform review: Windows / macOS (static + simulated on Linux)

Scope: `tool/scanner` (Dart) and `extension/` (TypeScript, read only). Everything so far only ran on Linux.
Tests: `tool/scanner/test/platform/` (`dart test -j 1 test/platform`), `extension/test-platform/`
(`npx vitest run --config test-platform/vitest.config.mts`). Both green here.

## Findings
Sev: H = breaks a feature, M = wrong result/degraded, L = edge. Status: FIXED, REPORT (file owned by another agent), VERIFY (needs real OS).

| Sev | Location | Issue | Status |
|-----|----------|-------|--------|
| M | discovery.dart `relPosix` | File on another drive/share: `p.relative` returns an absolute path, `joinAll` made `D:\x/y`, which slipped past every `startsWith('..')` guard. Also hard-coded `p.*` (no context to simulate). | FIXED: `context:` param, absolute result mapped to `../_/...` |
| L | discovery.dart `GitignoreFile.parse`, `readExcludeFile` | A BOM from Windows editors glues to the first pattern (file reads strip it, string callers such as git blobs do not). | FIXED (strip) |
| L | report.dart SARIF `uri` | Raw path in a URI field: spaces / `%` / `#` / `\` produce invalid SARIF URIs (common in Windows trees). | FIXED: `_sarifUri` (`/` kept, segments percent-encoded) |
| M | scan.dart:467 `gitChangedFiles` | `git diff --name-only` / `ls-files` without `-z` or `-c core.quotepath=off`: non-ASCII names are returned quoted (`"\303\251.dart"`), so `--changed-since` silently drops them (macOS NFD names, Windows, Linux). `trim()` also eats names with edge spaces. | REPORT: use `-z` |
| M | wow/precommit.dart:18-25 hook script | (a) `git diff --cached --name-only ... | grep '\.dart$'` is not `-z`: quoted non-ASCII names end in `"` and are skipped. (b) `$SAROPA_SCAN` is expanded unquoted: `--command "C:\Program Files\Dart\bin\dart.exe run saropa_scan"` word-splits at the space. Script is LF-only, single-quote-safe (tested). | REPORT: quote via `eval`/function, use `-z` + `xargs -0`/`read -d ''` |
| M | progress.dart:161 | `stderr.hasTerminal` is true on legacy Windows consoles (no VT): bar prints raw `\x1B[K`. | REPORT: also require `stderr.supportsAnsiEscapes`, honour `NO_COLOR`/`TERM=dumb` |
| M | verify/exec_sandbox.dart:41-56 | Windows scrubbed env has `PATH=<exeDir>;C:\Windows\System32` (hard-coded drive), no `SystemRoot`-relative PATH, `HOME/USERPROFILE/TEMP` set to the work dir so `%LOCALAPPDATA%\Pub\Cache` is gone: pub-resolved samples cannot import packages. | REPORT: pass `PUB_CACHE`, build PATH from `%SystemRoot%` |
| L | verify/exec_sandbox.dart:84,104 | RSS watchdog is Linux-only (`/proc`); on macOS/Windows only timeout + output cap apply. `kill(sigkill)` on Windows = TerminateProcess of the child only, not grandchildren. | REPORT |
| M | assure/project_tests.dart:73, assure/differential.dart:99 | Pub cache = `PUB_CACHE ?? $HOME/.pub-cache`: `HOME` is unset on Windows, and the default there is `%LOCALAPPDATA%\Pub\Cache` (verify/imports.dart:108 already does this right). | REPORT: share one helper |
| L | cache.dart:126, clones/similarity/graph.dart:162, fix/journal.dart:89, provenance/comments.dart:487 | temp-file + `renameSync` over an existing target. Works on Windows (replace semantics) but throws `PathAccessException` if an AV scanner / editor / second scan holds the target open. graph.dart uses a fixed `.tmp` name (two concurrent dupes runs collide). | journal/comments: no change (errors surface, no corruption); cache/graph REPORT: retry 3x, unique tmp name |
| L | wow_share.dart:21,42 | `chmod 600` skipped on Windows, so the share pepper is protected only by profile ACLs. Pepper lives in `%USERPROFILE%\.saropa_scan` (fine, not `%APPDATA%`). Same for hook `chmod +x` (git-bash does not need it). | REPORT/accept |
| L | cli.dart:112 | `ProcessSignal.sigterm.watch()` throws on Windows; wrapped in `try`, SIGINT still registered first. OK. | OK, VERIFY once |
| L | discovery.dart, config.dart globs | Case-sensitive matching (exclude, baseline, gitignore) vs case-insensitive APFS/NTFS and git `core.ignorecase`; macOS NFD file names vs NFC globs (no normalisation). `A.DART` is not scanned. | REPORT: add `caseSensitive` flag to GlobSet, default from `core.ignorecase`; NFC-normalise rel paths. Current behaviour pinned by a test |
| L | config_edit.dart | Editing a BOM'd config drops the BOM (reads strip it, writes do not re-add). CRLF/LF is preserved (tested). | accept |
| L | Long paths | No `\\?\` handling anywhere: `.saropa_scan/undo/<id>/files/N.bak` plus deep trees can pass 260 chars on Windows without `LongPathsEnabled`. | VERIFY |
| OK | fix/*, provenance/*, journal | BOM + CRLF byte-faithful (SourceFile, normalizeEol on edits, strip keeps BOM/CRLF), manifest paths always `/`, `_isSafeRel` rejects drive/UNC/`..\`, timestamps have no `:` in file names, `safeProjectPath` resolves root first (macOS `/var`->`/private/var`). All covered by tests. | tested |
| OK | Pre-commit hook, `git` | `Process.run('git')` without shell: fine with `git.exe`; `git.cmd` shims would fail (rare). `core.autocrlf` only matters for blob hashes (provenance hashes post-clean-filter, see VERIFY). | VERIFY |
| governor | `nice`/priority | `lib/src/governor/` does not exist yet. Requirements: no `nice`/`ionice` on Windows (use `wmic`/PowerShell `PriorityClass` or skip), `renice` needs a pid, macOS has `nice` but no `ionice`; `sigterm` handling as above. | pending |

### Extension (read only, owned by another agent)
| Sev | Location | Issue |
|-----|----------|-------|
| M | src/core/spawn-safety.ts:7 (`META`) | Refuses `( ) % ! ^ { } $` in exe and args although `shell:false`. `"C:\Program Files (x86)\...\dart.exe"` and `C:\100%\...` are rejected (pinned with `it.fails` in `test-platform`). Restrict META to control chars or only apply on shell use. |
| L | src/cli/cli-discovery.ts:82 | Legacy fallback `dart` is `dart.bat` under Flutter on Windows: spawn with `shell:false` gives ENOENT/EINVAL, and `validateCommand` forbids `.bat`. Resolve `dart.exe` from the SDK or document `saropaUtils.cli.path`. |
| L | src/cli/cli-node.ts:20 `whichOnPath` | Reads `env.PATH`; a copied env on Windows has `Path`. Fine with `process.env`. No PATHEXT, so callers must pass `.exe` (they do). |
| L | src/exclude/exclude-glob.ts:62, src/scan/workspace-files.ts:21 | Case-sensitive glob matching on case-insensitive hosts. |
| L | package.json `vsix`, `.vscodeignore` | `vsce package` has no `--target`; bundled layout `bin/<platform-arch>/` matches vsce targets, so CI must run `vsce package --target win32-x64|darwin-arm64|darwin-x64|linux-x64` after placing the right binary. `bin/` is not ignored (good). |
| OK | scanner-client.ts:81, cli-node.ts:93-100 | `detached` only off Windows, `taskkill /T /F` with `.on('error')` fallback, `windowsHide`, `shell:false`; EOL via `doc.eol`; report file names avoid `:`; `path.relative(...).split(path.sep).join('/')`. |

## Fixed in this pass
discovery.dart (relPosix context + cross-drive guard, BOM), report.dart (SARIF uri). New tests: 36 Dart (`test/platform/*`), 21 TS (`extension/test-platform`).

## Needs verification on real OS
1. Windows: `dart test` of whole package; `dart compile exe bin/saropa_scan.dart -o saropa_scan.exe`; run `saropa_scan.exe scan <repo with spaces and (x86)>`; check JSON `file` values contain no `\`.
2. Windows: `saropa_scan hooks install`, commit with a staged `é.dart`; a hook command containing a space; confirm CRLF-free hook runs in git-bash and in GUI clients.
3. Windows: `fix` then `undo` on a file open in VS Code and with Defender real-time scanning on (rename over open file); path > 260 chars with and without LongPathsEnabled.
4. Windows: junction inside the repo (`mklink /J`): scan must not follow it, `fix` must refuse it (`safeProjectPath`).
5. Windows: `core.autocrlf=true` checkout, `provenance verify` after a scan+fix commit (hashes must come from clean-filter blobs, no false drift).
6. Windows legacy cmd.exe and PowerShell 5: `--progress auto` output; Ctrl+C and `taskkill` while `scan` runs (exit 130, cache not corrupt); extension cancel kills `dart` grandchildren.
7. macOS: filename `é.dart` created as NFD (`touch $'e\xcc\x81.dart'`) with `--exclude 'é*'`, baseline, `--changed-since`; case-insensitive volume with `Lib/**` exclude; `/var` vs `/private/var` root; `/tmp` symlink.
8. macOS: downloaded `saropa_scan` run from VSIX or globalStorage (quarantine / Gatekeeper, arm64 signature, exec bit survives VSIX unzip: `isExecutableFile` demands X_OK).
9. Extension on Windows/macOS: `npm test`, `vsce package --target ...`, install VSIX, run scan with workspace on another drive and on a UNC share (drive letter case from `uri.fsPath` is lower-case).

## Recommended CI matrix
- `dart test -j 1` (tool/scanner) on `ubuntu-latest`, `windows-latest`, `macos-latest` (macos-latest is arm64; add `macos-13` for x64). Run `test/platform` first as a fast smoke job.
- Extension: `npm ci && npm run check-types && npx vitest run && npx vitest run --config test-platform/vitest.config.mts` on the same three OSes; Node 20 and 22.
- Release: build `dart compile exe` per OS, assert `.exe` name on Windows (tool/package_release.dart already does), `vsce package --target` per OS, run `saropa_scan --version` from the packed VSIX on each runner.
- Add `git config --global core.autocrlf true` as a second Windows job variant, and `core.longpaths true`.
- Use `defaults: run: shell: bash` for scripts so the same commands work everywhere.
