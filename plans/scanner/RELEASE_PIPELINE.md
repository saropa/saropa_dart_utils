# Scanner release pipeline

Goal: users of the VS Code extension never need Dart. The AOT-compiled `saropa_scan` ships with
(or is downloaded by) the extension. Extension discovery order: setting (`saropaUtils.cli.path`) > bundled binary > PATH >
download > `dart run`.

## Flow
1. `scanner.yml` (PR/push, path-filtered; also `workflow_call`): analyze, embedded-catalog freshness
   (`dart run tool/gen_embed.dart` + `git diff --exit-code lib/src/catalog/builtin_catalog.g.dart`),
   version coherence, `dart test -j 2` under `timeout 20m`, then the `exe` matrix: compile, check
   `--version`, smoke test, name + SHA-256, upload artifact `saropa_scan-<platform>`.
2. `extension.yml`: compile/lint/test, universal VSIX, fails if anything under `extension/bin` is tracked.
3. `release-scanner.yml` (tag `scanner-vX.Y.Z`, or manual dispatch = dry run): reuses scanner.yml,
   checks tag == pubspec version, builds 5 platform VSIXes + 1 universal VSIX, then creates a DRAFT
   GitHub Release with binaries, `.sha256` files, `SHA256SUMS.txt`, manifest, VSIXes.

## Platforms and runners
linux-x64 `ubuntu-latest`; linux-arm64 `ubuntu-24.04-arm` (free for public repos; remove the row
if the repo is private); macos-x64 `macos-15-intel`; macos-arm64 `macos-latest`; windows-x64
`windows-latest`. `dart compile exe` is host-native, so each binary is built on its own platform.
VSIX targets: linux-x64, linux-arm64, darwin-x64, darwin-arm64, win32-x64.

## Naming
- Binary: `saropa_scan-<ver>-<os>-<arch>` (`.exe` on windows); checksum `saropa_scan-<ver>-<os>-<arch>.sha256`
  (`<hex>  <filename>`); manifest `saropa_scan-manifest.json`.
- Manifest: `{version, tag, urlPattern, assets: {"<os>-<arch>": {file, url, sha256, size}}}`.
  URL: `https://github.com/<repo>/releases/download/scanner-v<ver>/<file>`.
- VSIX: `saropa-utils-<vsce-target>.vsix`, `saropa-utils-universal.vsix`.
- Helper: `tool/scanner/tool/package_release.dart` (`check-versions`, `checksum`, `manifest`);
  smoke test: `tool/scanner/tool/release/smoke_test.sh <exe> <demo-dir>`.

## Version rule
The extension bundles scanner X.Y.Z. Required equal: `tool/scanner/pubspec.yaml` version ==
`scannerVersion` const (lib/src/cache.dart) == `saropa_scan --version` == `extension/package.json`
top-level `"scannerVersion"` (to be added by the extension owner; CI warns while absent) == tag.

## Bundled binary (not committed)
Release jobs copy the binary to `extension/bin/<vsce-target>/saropa_scan[.exe]` before `vsce package`.
Required ignore lines (outside this pipeline's files):
- `.gitignore` (root or extension): `extension/bin/`
- `extension/.vscodeignore`: do NOT ignore `bin/**`; the universal VSIX simply has no `bin/`.

## How users get the CLI
1. Bundled: install the platform VSIX (Marketplace picks the right target automatically).
2. Download on first run: universal VSIX fetches the manifest, picks `<os>-<arch>`, verifies SHA-256
   and size before marking executable (extension agent implements).
3. Release binary: download from the GitHub Release; verify with `sha256sum -c *.sha256`.
4. `dart pub global activate --source path tool/scanner` (needs Dart; package is `publish_to: none`).

## Manual publishing (never automated)
Review the draft release, then publish the draft, then run `vsce publish --packagePath ...` and
`ovsx publish ...` locally or in a manually approved environment. Secret names only: `VSCE_PAT`,
`OVSX_PAT`. pub.dev is not used.

## Unverified
- No workflow was run (no GitHub Actions here); YAML only parsed with PyYAML, `actionlint` not run.
- `package_release.dart` and `smoke_test.sh` not executed (no Dart SDK in this sandbox; `bash -n` only).
- Smoke test assumes `doctor --json` has no `"fail"` check and `scan -f json` exits 0/1; the
  "library index" is only exercised via doctor/scan, not asserted explicitly.
- macOS binaries are unsigned/un-notarized (Gatekeeper quarantine on browser downloads); Windows unsigned.
- Current mismatch: pubspec `0.1.0` vs `scannerVersion` `0.2.0`; check-versions will fail until fixed.
