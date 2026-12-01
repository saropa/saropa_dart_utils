# saropa_scan: status (one page)

Checked 2026-12-01 against the current tree (version 0.1.0, pre-release). "Verified" means the compiled executable was built from a private copy of this tree and the command was run on a copy of `tool/scanner/demo` (or as stated). "Measured" numbers come from the documents named and carry their caveats.

## 1. Purpose

Find where code could use `saropa_dart_utils` (primary): hand-written catalog rules and a library match run together in `scan`. Find repeated code worth extracting (also useful without the package): `scan --repeated` or `dupes`. Rewrite with undo and optional git provenance. A separate package (`tool/scanner`), so the published library gains no dependencies; the VS Code extension "Saropa Utils" (`saropa.saropa-utils`) shells out to the CLI.

## 2. What works, and how it was verified

| Piece | State |
| --- | --- |
| `--help` at top level and for every command (27 commands, grouped) | verified |
| `scan` on the demo: 39 opportunities shown, 43 with `--all`, 17 `safe`; `--no-lib-match` 38; `--repeated` adds 1 cluster; `--resolve` 40; `--fail-on warning` exit 0; `--low-priority low` and `skip` 35 | verified |
| `libmatch` on the demo: finds the planted `distinctBy` copy as `safe` (inlining round trip) that no catalog rule covers; 7 library findings agree with catalog rules | verified |
| `dupes` on the demo: 1 cluster (3 report functions); presets strict, balanced and exploratory run | verified |
| `fix --dry-run`, `fix` (16 safe fixes in 9 files), `fix --undo`, `fix --safety review` (42 applied) on a copy | verified; after the review run one finding remains (the `distinctBy` statement replacement is reported again), not investigated |
| Provenance on a git copy: `--branch auto --commit-per rule` gives 9 commits with trailers (real catalog hash), `verify-provenance` ok, `revert --dry-run`, `comments strip --dry-run` | verified (one scenario) |
| `doctor --json` (checks: sdk, package_config, catalog, config, excludes, low-priority, cache, last-run, versions, libindex, environment, governance; `versions.*`), `explain` (file and rule), `stats`, `search`, `helpers` (now finds the 3 planted helpers) | verified |
| Resource governor: two simultaneous `scan --lock fail` runs, the second exits 75 naming the holder | verified on Linux |
| Type-ambiguous rules auto-resolved, with a syntactic fallback when no SDK is found (warning printed) | verified on the demo; the demo has no `pub get` |
| Strict verification default; `--lenient-verification` and `strictVerification` are wired; footer shows "4 safe rules downgraded (unverified)" | verified. Coverage: 246 of 250 declared-safe patterns proven (`VERIFICATION.md`); `catalog --list` at load prints 244 verified, 4 downgraded (the two counts differ by de-duplicated rules) |
| Embedded catalog and library index in the AOT executable: 1524 entries, 543 matchable rules, 256 ids, 1102 util members, catalog hash `#24e26015`, identical to the disk copy | verified |
| State directory gateway (refuses symlinks and escapes, HMAC-sealed caches) | in code and unit tests; not attacked end to end |
| Tests: `dart test` is the fast suite (about 45 s, about 2,100 tests exist); `-P all -j 1` runs everything; `-P ci` | structure documented in `tool/scanner/test/README.md`; the full suite was not re-run for this page |


## 2b. Test results (final run, 2026-12-01, commit `8bdd02b`)

| Suite | Command | Result |
| --- | --- | --- |
| Scanner, everything | `cd tool/scanner && dart test -P all -j 1` | 2,496 passed, 3 skipped, 0 failed (Linux, as root; self-run, not CI) |
| Scanner, fast preset | `dart test` | about 45 s (`test/README.md` explains the tags) |
| Security attack suite | `dart test test/security3` (inside the run above) | passes; all seven attacks that worked at first were fixed and their tests un-skipped |
| Extension | `cd extension && npm test` | 176 passed, 7 skipped (the 7 need the compiled CLI) |
| Extension in a real host | code-server, VS Code 1.105, headless | trusted and untrusted runs pass after the activation-crash fix; never in the Electron desktop app |

Not run anywhere: Windows, macOS, GitHub Actions, `dart pub publish --dry-run`.

## 3. Measured results (with caveats)

- Dogfood on 15 real codebases (10 apps, 5 packages, 1,873 kLOC; `DOGFOOD.md`): 0.72 catalog findings per kLOC at the default display tier (20 to 1 spread across apps), measured before the precision fixes.
- Catalog precision after the fixes: 95 percent (38 of 40, 2 unsure) on a fresh sample from five of those codebases (`DOGFOOD_FIXES.md`). Hand-labelled by the same party that made the fixes, plus or minus 7 points; type-ambiguous rules now sit below the display tier, so some true hits are hidden until the type is resolved.
- Library match: exact tier 11 of 11 sampled (five in test code); near tier 2 of 22 and mostly silent or noisy on real apps (8 findings in 1.87 million lines at the default preset).
- `dupes`: precision about 52 percent on a strict reading after the noise filters, up from 10 percent (figure from the fix commit; the labelled sample is not archived).
- Benchmarks are on planted copies made with the same normalisation the detectors use, so they flatter them: library-match member-correct recall 69 percent on 403 mutated util members (catalog alone 14 percent; 100 percent of suggested calls correct); clone-injection recall on this repo's `lib`: type 1 46 percent, type 2 61 percent, whole functions 77 percent, partial blocks 32 percent, 0 decoy false positives, type 3 not measured (about 23 samples per type, under 20 points is noise). These benchmark figures were not re-run for this page.

## 4. Known problems and limits

- Never run on Windows or macOS; the governor's platform code is parser-tested on canned text only. CI for three operating systems is written, never seen running.
- The extension has run in a real extension host only under code-server (headless), not desktop VS Code.
- Matching is syntactic unless a type is resolved. A default `scan` still flags the demo's custom `Stack` as `list.lastOrNull` with a `safe` fix; `scan --resolve` drops it. `--resolve` has only been used on small projects.
- Library duplicates are rare in well-factored code (8 candidates in 15 real codebases at the default preset).
- Hash engines miss differently structured re-implementations: 0 of 40 hand-written cases at the default preset (catalog rules 2 of 40).
- About a third of real catalog findings are one-token swaps (`?? []`, `isBetween`); a rule can match one clause of a longer `&&` chain; a rule can propose replacing a util's own helper when the library itself is scanned.
- `dupes` is much better on whole functions than partial blocks.
- Execution (`catalog --verify`, `verify-equivalence`) has no network or filesystem isolation (opt-in only).
- `--max-cpu` is duty cycling, not a cap; `--max-memory` sees the whole process.
- The security re-check (`research/16_security_recheck.md`) predates part of the fixes; items beyond the state-directory gateway were not re-audited here.
- `fix --safety review` also applies the hidden low-confidence findings.

## 5. Open decisions for the owner

- Scope against other Saropa extensions (metrics and dead code versus saropa_lints); how findings are shared (a diagnostics envelope with source `saropa_dart_utils` is agreed in principle, not built; see `RESPONSE_saropa_lints_package_api.md`).
- Whether to hide the near tier of the library match by default, or keep it behind `--preset loose`.
- Whether to add the utils the dogfood run found missing (`startsWithIgnoreCase`, `startsWithAnyOf`, `isBlank`, `daysBetween`, `associateBy`; `UTIL_GAPS.md`); rules wait for the utils.
- Rule DSL v2 or keep JSON seeds; daemon or LSP now or later; whether the unified hash engine (`--engine ulf`, reserved) replaces the classic clone detector (needs a benchmark gate first).

## 6. Next steps

1. Run the full test suite on a quiet tree (`dart test -P all -j 1`) and record the count here.
2. Run the executable and the extension on Windows and macOS; fix what breaks.
3. Run the extension in desktop VS Code.
4. Re-run the 15-codebase dogfood with the current build (auto-resolve, noise filters) and label the samples independently of the fixer.
5. Normalise control-flow variants (early return versus ternary, loop forms) so differently structured re-implementations can match; use `bench/human/` as the regression set.
6. Whole-conjunction matching for `isBetween` and `isCloseTo`; skip self-definitions when the scanned package is the util source.
7. Release pipeline (`RELEASE_PIPELINE.md`) run once on GitHub; pub.dev publishing (`ROLLOUT.md`).
