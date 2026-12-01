# Review guide (for reviewers from another Saropa project)

Scope: branch `claude/dart-utils-code-scanner-xlqe4r`, 126 commits, 601 files, +135k lines, `lib/` untouched (`git diff origin/main --stat -- lib pubspec.yaml` is empty). Claims marked (unverified) were not run for this guide. Paths are relative to the repo root.

## Reading order (5 docs, about 45 minutes)

1. `plans/scanner/STATUS.md`: one page; what works, what is measured, what is not.
2. `tool/scanner/README.md`: commands, safety model, state directory, exit codes.
3. `plans/scanner/ARCHITECTURE.md` (or `tool/scanner/docs/ARCHITECTURE_OVERVIEW.md`): pipeline and module map.
4. `plans/scanner/research/16_security_recheck.md`: threat model and open findings (S2-x).
5. `plans/scanner/RELEASE_PIPELINE.md`: how binaries reach the extension; then `plans/scanner/PLATFORM_REVIEW.md` if you own Windows/macOS.
Optional: `DOGFOOD.md` (15-codebase run), `unified/00_SYNTHESIS.md` (clone-detection design), `RESPONSE_saropa_lints_package_api.md` (cross-project contract).

## The 10 files that matter most (`tool/scanner/`)

- `bin/saropa_scan.dart`: thin entry; calls into `lib/src/cli.dart`.
- `lib/src/cli.dart`: command table, option parsing, governor setup, exit-code mapping.
- `lib/src/pipeline.dart`: orchestrates catalog match, libmatch, dupes; `exitCodeFor`; the shared result types.
- `lib/src/scan.dart`: file discovery to findings; `--changed-since` git handling.
- `lib/src/match/`: lexer, token matcher, guards (`guards.dart`), suppression; the catalog rule engine.
- `lib/src/libmatch/`: util index, unifier, round-trip (inline the util back and compare) for "this code copies a util".
- `lib/src/clones/`: block extraction, normalisation, hashing, anti-unification, noise filters (`noise/`), cluster building.
- `lib/src/fix/`: `fix_runner.dart`, run journal (`journal.dart`: `atomicWrite`, `safeProjectPath`), undo.
- `lib/src/governor/`: single-flight lock, machine slots, priority, adaptive jobs; owns exit 75.
- `lib/src/state_dir.dart` and `lib/src/verify/`: the only gateway to `.saropa_scan/` (symlink/escape refusal, HMAC-sealed caches); and the sandbox that executes generated code (`exec_sandbox.dart`, `imports.dart`).
Also: `lib/src/resolve/` (analyzer-based type resolution), `lib/src/catalog/builtin_catalog.g.dart` (generated; do not review by hand, CI checks freshness).

## Extension: 8 key files (`extension/src/`)

- `extension-activation.ts`: activation, wiring; `commands.ts`: command registration.
- `api/scanner-api.ts`, `api/api-types.ts`: the public `ScannerApi` (apiVersion 1).
- `cli/cli-discovery.ts`, `cli/cli-manager.ts`, `cli/cli-manifest.ts`: setting > bundled > PATH > download (SHA-256) > `dart run`.
- `core/spawn-safety.ts`, `core/trust.ts`, `core/safe-path.ts`: `shell:false`, Workspace Trust gate, realpath containment.
- `scan/scan-service.ts` and `core/scanner-client.ts`: spawn, parse JSON/jsonl, policy, save-gate.
- `diagnostics/publish.ts`, `diagnostics/tree.ts`: Problems panel and tree. Also `report/report-html.ts` and `webview/webview-csp.ts` (CSP/nonce).
- `versions/needs-upgrade.ts`: needsUpgrade nudge; `package.json`: restricted settings (`command`, `scannerPath` are machine-scoped).

## Data contracts other projects can rely on

- JSON report (`scan -f json`): `{version: 1, tool: "saropa_scan", toolVersion, root, summary, findings[]}` plus additive keys (`report/report.dart`). Also `jsonl` (one finding per line), `sarif`, `md`, `html`.
- Finding: `kind, ruleId, file, range{startLine,startCol,endLine,endCol}, severity (info|warning), message, snippet, hash, fix{safety,edits,addImports}, related[], confidence`; additive `needsUpgrade: {minVersion}` (`models.dart`; the shape was read from code, not schema-tested here).
- Progress (`--progress jsonl`, stderr): events `start`, `progress`, `done`, `error`, plus governor `throttle` and `lock` (`progress.dart`, `governor/progress_events.dart`).
- Exit codes: 0 clean, 1 findings at/above `--fail-on`, 2 error, 75 lock or machine slot busy, 130/143 interrupted (README). Treat 75 as "retry later", not failure.
- `.saropa_scan/` (inside the scanned project): cache, run log, `last_run.json`, `history/`, undo journals, provenance manifests, `scan.lock`, reports. Treat as private; the layout is documented in the README but not versioned (unverified stability). A machine-level secret and slots live outside the repo (user cache dir).
- Extension `ScannerApi`: `apiVersion` = 1; `getFindings`, `getSummary`, `runScan`, `getUtilsVersionInfo`, change event. Additions are optional fields; breaking changes bump the version.
- Agreed in principle, NOT built: a diagnostics envelope with source `saropa_dart_utils`.

## Sharp edges

- Security model: the scanned repo is hostile. All state I/O goes through `state_dir.dart`; the HMAC key is outside the repo. Re-check which S2 items in `16_security_recheck.md` are still open (the doc predates some fixes; unverified).
- Code execution is opt-in only: `catalog --verify`, `verify-equivalence` (`--allow-exec`), and the assure/differential harnesses. No network or filesystem isolation, Linux-only RSS watchdog; Windows kills the child only.
- The resolver (`--resolve`, auto-resolve) runs the Dart analyzer against the target's `package_config.json`; it reads package code and has only been used on small projects.
- `fix --safety review` applies hidden low-confidence findings; `comments strip` and `revert` modify files and history (git).
- The extension runs a downloaded binary: check the manifest, checksum and trust paths before approving.
- Never run on Windows or macOS; three CI workflows have never run on GitHub.

## 12 review questions for maintainers

1. Should `tool/scanner` and `extension/` live in this repo, or move to their own repo before pub/Marketplace release?
2. Is the 126-commit history (55 `wip:`) acceptable, or do you want the six-PR split in `PR_DESCRIPTION.md`?
3. Who owns the committed root `.saropa_scan/` files (3 run artifacts)? They should be removed.
4. Does the near tier of library match (2 of 22 correct sampled) stay behind `--preset loose`, or be removed?
5. Is `strictVerification: true` (4 safe rules downgraded) the right default?
6. Which utils from `UTIL_GAPS.md` (`startsWithIgnoreCase`, `isBlank`, `daysBetween`, ...) should be added to `lib/` so the waiting rules can ship?
7. Should the scanner pin a minimum `saropa_dart_utils` version per rule (`needsUpgrade`), and who maintains the catalog hash/version link?
8. Overlap with saropa_lints (metrics, dead code, diagnostics envelope): shared contract now, or later?
9. Is the opt-in execution model (no OS sandbox) acceptable, or must verify run in a container?
10. Do you accept the extension's download-at-runtime path, or require a bundled binary only?
11. Are the three workflows (5-platform matrix, draft release on tag `scanner-v*`) acceptable for this repo's runners and secrets policy?
12. What is the bar for first release: full suite green record, Windows/macOS runs, desktop VS Code run, independent precision labelling?
