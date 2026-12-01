# saropa_scan rollout plan

## Phase 0: readiness (now)
CI green for `scanner.yml` and `extension.yml`; docs in `tool/scanner/docs/`; resolve the compiled-binary catalog lookup (see risks).

## Phase 1: dogfood on saropa repos
1. Run `scan` on saropa_dart_utils itself and 2-3 other saropa Dart/Flutter repos; `--format json` for triage.
2. Tag each finding true/false positive; demote or drop noisy rules (lower `confidence`, move to `review`, remove `replacement`).
3. Run `fix --dry-run`, then `fix --safety safe` on a branch; require analyze + tests pass; verify `--undo`.
4. Adopt via baselines + `--changed-since` in CI on one repo, `--fail-on none` first, then `warning`.
Exit criteria: false-positive rate under ~5% for `safe` rules; zero broken builds from `safe` fixes across all dogfood repos; scan of a large repo completes in an acceptable time (set the target during dogfood).

## Phase 2: CLI distribution
- Release binaries: tag `scanner-v*`, build via the matrix in `scanner.yml`, attach linux/macos/windows exes to a GitHub release (plus bundled `assets/catalog`).
- Pub: `dart pub global activate --source path tool/scanner` for internal use. Public `dart pub global activate saropa_scan` requires removing `publish_to: none` and a separate pub.dev package; decide after Phase 1.

## Phase 3: VS Code extension
1. Create the `saropa` publisher on the Marketplace; create an Azure DevOps PAT (scope Marketplace: Manage) and store it as repo secret `VSCE_PAT`; also register on Open VSX (`OVSX_PAT`).
2. Verify `package.json` (icon, repository, license, README, changelog), then `vsce package` from CI artifact.
3. Pre-release first: `vsce publish --pre-release`; install the VSIX on a clean profile and confirm the CLI is discoverable (`saropaScan.command` / `scannerPath`).
4. Promote to stable; later add a tag-triggered publish job.

## Versioning
- CLI/library `saropa_scan` and extension: independent SemVer; extension declares the minimum CLI version it needs and checks it at startup.
- Catalog versioned by its JSON `version` field and tracked to the `saropa_dart_utils` release it was generated from. A rule referencing a util must not ship before that util is released. `catalog --refresh` runs as part of each library release.
- Breaking changes to the Finding JSON, config keys or exit codes bump the minor (0.x) or major (1.x+) version.

## Support policy
Latest minor of CLI and extension supported; older versions best-effort. Catalog fixes ship as patch releases. Dart SDK >=3.5 and the current stable VS Code minus ~6 months. Bugs triaged via GitHub issues; a wrong `safe` fix is a high-priority bug (rule demoted to `review` immediately).

## Risks
| Risk | Mitigation |
|---|---|
| Wrong `safe` fix breaks user code | conservative tiers, dry-run default in docs, journal + `--undo`, dogfood gate |
| False-positive noise erodes trust | confidence thresholds, baselines, suppression comments, low-priority mode |
| Compiled exe cannot find `assets/catalog` | bundle catalog beside binary, `SAROPA_SCAN_CATALOG`, test the exe in CI smoke step with a scan |
| Catalog drifts from library (rule points at removed/renamed util) | refresh on release, CI check that catalog imports resolve |
| `analyzer` major bumps / Dart SDK breakage | pin ranges, scheduled CI, small analyzer surface |
| Extension and CLI version skew | min-version check, joint release notes |
| Marketplace publishing delays (publisher verification, PAT expiry) | start in Phase 0; document PAT rotation |
| Scan speed on large repos | cache, `--changed-since`, exclude globs; measure in dogfood |
| Runner stub commands unavailable in a build | `dupes`/`fix` wiring checked by CLI test and exe smoke test |
| Windows path/glob differences | Windows job in CI, `/`-normalized globs |
| Supply-chain / token leakage | least-privilege secrets, pinned action versions |
