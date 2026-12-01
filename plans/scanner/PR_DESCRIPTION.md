<!--
  Draft PR body for branch claude/dart-utils-code-scanner-xlqe4r -> main. Mirrors .github/PULL_REQUEST_TEMPLATE.md.
  Figures were taken from the tree on 2026-12-01 (git diff origin/main). Nothing here was opened or pushed.
  Reviewers from other projects: start with plans/scanner/REVIEW_GUIDE.md.
-->

## Status

**IN DEVELOPMENT** (pre-release: scanner 0.1.0, extension 0.2.0; nothing published). Recommended to merge as the split in "Suggested merge strategy", not as one 126-commit PR.

## Description

### Summary

- Adds `saropa_scan`, an optional developer tool, plus the "Saropa Utils" VS Code extension. Both live in this repo and are excluded from the pub.dev package.
- Main job: find hand-written code that a `saropa_dart_utils` call can replace (543 catalog rules plus a library-match stage over 1,102 util members), with a confidence score and a safety tier per suggestion.
- Second job: find repeated code worth extracting (`dupes`, `scan --repeated`); useful even when the project does not use this package.
- `fix` rewrites with undo (run journal) and optional git provenance.
- The scanner is a separate Dart package (`tool/scanner`), so the published library gains no dependency.
- The extension shells out to the compiled CLI and exposes a `ScannerApi` (apiVersion 1) to other extensions.
- Why: adoption of the utils is currently manual; this finds the sites and proves (where it can) that the replacement is equivalent.
- Size: 126 commits (55 titled `wip:`), 601 files, +135,576 / -1 lines, almost all additions under `tool/`, `extension/`, `plans/`.

### What's in it

| Area | Files | Notes |
| --- | --- | --- |
| `tool/scanner/` (Dart CLI) | 401 | `lib/src` (about 250 files: clones, commands, libmatch, verify, provenance, governor, ...), `test/` (118 files), `bench/`, `corpus/`, `demo/`, `docs/` (3 guides), README, CHANGELOG |
| `extension/` (TypeScript) | 114 | `src/` (95), `test-host/` real-VS-Code-host harness (14), `test-platform/`, build configs, README, CHANGELOG, LICENSE |
| `.github/workflows/` | 3 new | `scanner.yml` (analyze, embedded-catalog freshness, tests, exe matrix), `extension.yml`, `release-scanner.yml` (draft release; dry run on manual dispatch) |
| `plans/scanner/` | 59 | STATUS, ARCHITECTURE, DOGFOOD, PLATFORM_REVIEW, RELEASE_PIPELINE, `research/` (20), `unified/` (8), integration notes for saropa_lints |
| `bugs/` | 4 | BUG-001, 004, 005, 006 (reports against `lib/`, all Status Open; no fix is in this PR) |
| Small root edits | 6 | `.gitignore` (+`extension/bin/`), `.pubignore` (+`/extension/`, `/.saropa_scan/`), `analysis_options.yaml` (exclude `tool/scanner/demo/**`), `cspell.json`, `CHANGELOG.md` (+22), `README.md` (+27/-1: new "Finding opportunities with saropa_scan" section; old script section kept as "Older script") |
| Stray run artifacts | 3 | `.saropa_scan/` at repo root (cache, history, last_run.json) was committed by mistake; remove before merge (see Checklist) |

### What is NOT changed

- `lib/`: untouched. Verified: `git diff origin/main --stat -- lib pubspec.yaml` prints nothing.
- Published package contents: `/tool/`, `/extension/`, `/plans/`, `/bugs/`, `/test/`, `/.saropa_scan/` are all listed in `.pubignore`, so the tarball differs from main only through README.md and CHANGELOG.md (not re-checked with `dart pub publish --dry-run`: unverified).
- `pubspec.yaml`, dependencies, public API, existing tests.

### How to try it in 5 minutes

Needs the Dart SDK (3.5+). Run from a checkout of this branch. Commands below were run against a private copy on 2026-12-01 (built with `dart compile exe`, version 0.1.0).

```bash
cd tool/scanner && dart pub get
dart compile exe bin/saropa_scan.dart -o /tmp/saropa_scan      # or: dart run bin/saropa_scan.dart <args>
cp -r demo /tmp/demo                                            # work on a copy: fix edits files
/tmp/saropa_scan --help                                         # 27 commands, grouped
/tmp/saropa_scan scan /tmp/demo                                 # expect: 39 opportunities in 13 files, exit 1
/tmp/saropa_scan scan /tmp/demo --repeated -f json | head -40   # JSON report, version 1
/tmp/saropa_scan fix /tmp/demo --dry-run                        # diff only
/tmp/saropa_scan fix /tmp/demo                                  # applies the safe tier (16 fixes, 9 files per STATUS.md)
/tmp/saropa_scan fix /tmp/demo --undo                           # restores everything
/tmp/saropa_scan doctor /tmp/demo
```

The demo has no `pub get`, so a "No package_config.json" warning is expected. If another scan holds the machine slot the tool waits up to 60 s (`--lock fail` exits 75 instead). Extension: `cd extension && npm ci && npm test`; press F5 in VS Code to launch it (see the "VS Code extension" section of the root README.md).

### Verification status

| Item | How | Result |
| --- | --- | --- |
| CLI help, scan, dupes, libmatch, fix/undo/review on demo | compiled exe on a copy of `demo/`, see STATUS.md section 2 | verified 2026-12-01 (scan counts re-run for this page: 39 shown, catalog #24e26015) |
| Fast Dart suite | `cd tool/scanner && dart test` (about 45 s) | run as part of the full run below |
| Full Dart suite | `cd tool/scanner && dart test -P all -j 1` (slow, exec, git tests included) | **2,496 passed, 3 skipped, 0 failed** at `8bdd02b` (2026-12-01, Linux, running as root, `nice -n 5`); self-run, not CI |
| Extension unit tests | `cd extension && npm run compile && npm run lint && npm test` | compile and lint clean; **176 passed, 7 skipped** (the 7 need the compiled CLI via `SAROPA_SCAN_BIN`) |
| Real extension host | code-server (VS Code 1.105, headless), trusted and untrusted workspace, via `extension/test-host` | run twice; the first run found an activation crash (fixed, with a regression test); after the fix both runs pass with no workaround. Never run in the Electron desktop app |
| Dogfood | 15 real codebases, 1,873 kLOC (`DOGFOOD.md`); precision 95% (38 of 40) after fixes, self-labelled, +/-7 points | measured, not independent |
| Security | re-audit `research/16_security_recheck.md`; attack suite `test/security3` and report `research/20_security_verification.md` | 7 attacks found still working, all 7 fixed afterwards and their tests un-skipped (import allow-list, nesting guard in all stages, symlink-safe writes, regex shapes, hook/CI paths, hostile library index, file-size cap); the suite passes. Self-audit only, no independent review |
| Benchmarks | recall on planted copies (library match 69% member-correct on 403 mutated members) | flattering by construction; not re-run |
| NOT verified | Windows, macOS, desktop VS Code (Electron), the release pipeline (3 workflows never ran on GitHub), the download-and-verify flow against a real release, `pub publish --dry-run`, `--resolve` on large projects | open |

### Known limitations

- Matching is syntactic unless a receiver type is resolved: the default scan still flags the demo's custom `Stack` as `list.lastOrNull` with a safe fix (`--resolve` drops it).
- `dupes` precision is about 52% on a strict reading, better on whole functions than on partial blocks; hash engines miss re-implementations with different control flow (0 of 40 hand-written cases).
- About a third of real findings are one-token swaps (`?? []`, `isBetween`).
- `catalog --verify` and `verify-equivalence` execute generated code with no network or filesystem isolation (opt-in: `--allow-exec`).
- `--max-cpu` is duty cycling, not a cap. `fix --safety review` also applies hidden low-confidence findings.
- Pre-release: not published to pub.dev or the Marketplace; full list in `plans/scanner/STATUS.md` section 4.

### Risks and rollback

- Library users: none expected. `lib/` and `pubspec.yaml` are byte-identical to main; the tool is not in the published tarball.
- Repo hygiene: +135k lines in one history; 3 new CI workflows will start running on PRs (path-filtered; first-ever runs, so expect fixes; macOS/Windows jobs are the untested part).
- The extension executes a binary (bundled, downloaded with SHA-256 check, or from settings); gated by Workspace Trust, `shell:false`. Review `extension/src/cli/` and `core/spawn-safety.ts`.
- Rollback: a plain `git revert` of the merge (or of the squashed commits). Nothing in `lib/` or published artifacts depends on it. If CI proves noisy, disable the three workflows alone.

### Suggested merge strategy

Do not merge as 126 commits: 55 are `wip:` checkpoints. Preferred: split into six PRs, each squash-merged, in this order (each is independently reviewable; earlier ones do not depend on later ones).

1. **Docs and plans**: `plans/`, `bugs/`. Text only, no risk. (Root README/CHANGELOG edits wait for PR 2 so they do not describe code that is not there yet.)
2. **Scanner core**: `tool/scanner` `lib/src` except libmatch/verify/ulf/assure, `bin/`, `assets/`, `demo/`, `docs/`, `pubspec.*`, root README/CHANGELOG/.pubignore/analysis_options/cspell edits.
3. **Libmatch and verification**: `libmatch/`, `verify/`, `assure/`, `inline/`, `canon/`, `ulf/`, `tests_delta/`, `catalog/` embed generator. Highest security surface (executes generated code).
4. **Extension**: `extension/` (excluding CI), `.gitignore` entry.
5. **CI and release**: `.github/workflows/*`, `tool/scanner/tool/release/`, `tool/scanner/tool/package_release.dart`. Merge last so the workflows run against code that exists.
6. **Tests and bench**: `tool/scanner/test/`, `bench/`, `corpus/`, `dart_test.yaml`. In practice tests should ride with the PR they cover; keep this PR for cross-cutting e2e, fixtures and benchmarks.

Fallback if splitting is too costly: one squash commit per area above on this single branch, or a merge commit (keeps history, keeps the `wip:` noise). A plain squash into one commit is the least reviewable option. The `lib/`-untouched proof makes any of these safe for the library.

### Type of Change

- [x] ✨ New feature (non-breaking change which adds functionality)
- [ ] 🛠️ Bug fix (non-breaking change which fixes an issue)
- [ ] ❌ Breaking change (fix or feature that would cause existing functionality to change)
- [ ] 🧹 Code refactor
- [x] ✅ Build configuration change
- [x] 📝 Documentation
- [ ] 🗑️ Chore

### Checklist

- [ ] `git diff origin/main --stat -- lib pubspec.yaml` is empty (true at time of writing)
- [ ] Remove the committed `.saropa_scan/` at the repo root (3 files) and add it to `.gitignore`
- [ ] Commit or discard the 3 uncommitted working-tree edits (`plans/scanner/ARCHITECTURE.md`, `tool/scanner/lib/src/wow/precommit.dart`, `tool/scanner/demo/lib/validation/validators.dart`)
- [ ] `cd tool/scanner && dart analyze && dart test` passes; record the count in STATUS.md
- [ ] `cd extension && npm ci && npm test` passes
- [ ] `dart pub publish --dry-run` at the root shows no tool/extension/plans files
- [ ] Squash or split per the strategy above
- [ ] Maintainers answered the questions in `plans/scanner/REVIEW_GUIDE.md`
