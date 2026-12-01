# Bug sweep: handoffs for files owned by other agents

1. `cli.dart`: top-level `--help` lists only 6 of ~25 commands. Print every registered subcommand (name + description) in the top-level usage, e.g. iterate the same registry used for dispatch.
2. `scan.dart` + `pipeline.dart` (baseline dedupe): `writeBaseline` stores `findings.map(fingerprint).toSet()`, so a later identical-shape occurrence is hidden. A helper exists: `occurrenceFingerprints(List<Finding>)` in `models.dart` (first occurrence keeps the plain fingerprint, n-th gets `fp#n`; old baselines stay valid).
   - `writeBaseline`: `final fps = occurrenceFingerprints(findings).toSet().toList()..sort();`
   - the two filters (`scan.dart` ~l.216, `pipeline.dart` ~l.364): compute `final keys = occurrenceFingerprints(findings)` once (over ALL findings of the run, before any filtering) and test `base.contains(keys[i])` by index.
   Then remove the skip in `test/robustness/scan_fs_test.dart` ("baseline: second distinct occurrence ...").
3. `scan.dart` `--changed-since` (l.~474): the ref is passed to git as an option (`git diff --output=FILE` overwrites files). Add `--end-of-options` / validate the ref with `rev-parse --verify --end-of-options`, and put it after `--`. Test: `test/security2/recheck_test.dart` S2-1 (still failing).
4. `match/` safe-tier repeated holes: the identical-text guard exists (`_match` compares `prior` and `text`), but when a hole appears 2+ times in the pattern and its text contains a call or mutation (`g().isNotEmpty ? g().last : null`) the fix evaluates `g()` once instead of twice. Downgrade such a match to `review` (or add `holeIsSideEffectFree` for repeated holes automatically). Then remove the skip in `test/robustness/matcher_edge_test.dart` ("side-effecting receiver duplicated ...").
5. `doctor` looks for `assets/catalog` relative to cwd (diag_doctor.dart, commands/ not owned): use `defaultCatalogDir()` / the embedded catalog.
