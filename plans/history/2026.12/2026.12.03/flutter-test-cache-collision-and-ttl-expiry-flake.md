# Flutter test cache collision and TtlCache expiry flake

The release test run could hang or fail because concurrent `flutter test` processes copied their compiled kernel onto one shared file under `build/test_cache/`, and one `TtlCache` expiry test failed on a loaded machine because it relied on real delays with a 20 ms margin. A related defect in the batch retry loop let results from a discarded first attempt count toward the final totals, and the collision exception was not among the retried markers.

## Root causes

- **TtlCache test.** "re-setting a key refreshes its expiry" used real delays against a 60 ms TTL with 20 ms of slack. An overshooting delay expired the entry, giving `Expected <2> Actual <null>`. The failure was not reproduced.
- **hierarchy_utils_test load failure.** Four concurrent `flutter test` processes shared one kernel cache file under `build/test_cache/`, because flutter_tools names it by a hash of the dart defines. The suite load failed with `PathExistsException` (Windows errno 183). Reproduced in 1 of 30 runs before the fix and 0 of 30 after.
- **Retry accounting.** `_run_batch` wrote failures and test counts from every attempt into the shared progress object and removed none before retrying.
- **Retry markers.** `LOCK_MARKERS` did not include the `PathExistsException` copy failure.

## Changes in commit f5a4803

- `lib/caching/ttl_cache.dart`: optional `now` argument, defaulting to `DateTime.now`.
- `test/caching/ttl_cache_test.dart`: expiry tests driven by a virtual clock, including the exact expiry instant.
- `scripts/modules/test_runner.py`: each worker slot passes its own `--dart-define=SAROPA_TEST_SLOT=N`.
- `scripts/tests/test_test_runner.py`: checks that running batches never share a slot define.

## Follow-up changes

- `scripts/modules/test_runner.py`
  - Each attempt records what it added to the shared progress; a retried attempt is subtracted under the lock, which preserves results added by other workers. A `RETRY` line explains any `FAIL` line already printed.
  - Raw output is kept when the final attempt fails without a failing test result. The unused `_tails` helper was removed.
  - `LOCK_MARKERS` gained `PathExistsException: Cannot copy file to`. Markers are substring matches against non-JSON output, and against errors on `loading <path>` pseudo-tests. Errors and prints from ordinary tests are not matched.
- `scripts/tests/test_test_runner.py`: seven retry tests covering discarded results, concurrent worker results, retained raw output, both collision routes, and two cases that must not retry.
- `test/caching/ttl_cache_test.dart`: a test that a cache built without `now` expires entries (1 ms TTL, 50 ms delay; a late wake-up cannot make it fail).
- `CHANGELOG.md`: entries for the retry fix and the default-clock test.

## Verification

- `scripts/tests/test_test_runner.py`: 8 passed, 0 failed.
- Dart tests (`ttl_cache_test.dart`, `cache_test.dart`, `cache_interface_test.dart`): 19 passed, 0 failed
- `dart format` and `dart analyze` on the two TtlCache files: no changes needed, no issues.
- No file in `bugs/` covers this defect.

## Hardening changes

- **Collision matching.** `scripts/modules/flutter_clash.py` replaces `LOCK_MARKERS`. A line must name a shared directory (`build/test_cache` or `build/unit_test_assets`) and carry `PathExistsException` or errno 17, 32 or 183. `PathAccessException` and "being used by another process" still match on their own. Errors from ordinary tests are still not examined.
- **Shared test assets.** Flutter 3.50.1 source shows a real collision: `writeBundle` (`bundle_builder.dart`) deletes and rewrites `build/unit_test_assets` whenever `_needsRebuild` (`commands/test.dart`) reports it stale, which a `pubspec.yaml` version bump causes. `scripts/modules/asset_prime.py` runs the first file as its own batch and holds the other batches until it finishes.
- **Two runners on one checkout.** `scripts/modules/run_lock.py` holds an operating system lock on `build/test_runner.lock`. A second runner is refused with the holder's process id. The lock is released by the system when the holder is killed.
- **Concurrent rollback.** A test runs 8 threads over 20 rounds against one shared progress object, two batches per failing file. A snapshot-restoring rollback substituted in a throwaway run made it fail.
- **Dart define assumption.** `scripts/tests/test_flutter_assumptions.py` reads the local flutter_tools source and checks the define hashing, the define hand-off from the test compiler, and the `_needsRebuild` guard around `writeBundle`. It is skipped when no Flutter checkout is found.
- **Watchdog on POSIX.** `scripts/modules/process_tree.py` uses `taskkill` on Windows and `ps` plus `SIGKILL` elsewhere. A failed kill prints the process id and the manual step, then kills the parent.

## Hardening verification

- Script tests, run one file at a time: `test_test_runner.py` 10, `test_flutter_clash.py` 2, `test_asset_prime.py` 4, `test_run_lock.py` 3, `test_process_tree.py` 4, `test_flutter_assumptions.py` 3; 26 passed, 0 failed.

## Review fixes

- **Discarded attempts stay visible.** A retried first attempt is still subtracted from the totals, but its failed tests and raw output are kept (`scripts/modules/retry_log.py`) and printed with the final report as "Failed on first attempt", without failing the run. The `RETRY` line and the report entry name the trigger: stall, load collision or output collision.
- **Stall detection.** The watchdog sets an explicit flag before killing. The earlier check of the last output time was reset by buffered lines drained after the kill.
- **Output still open after a kill.** If the output has not ended 15 seconds after a watchdog kill, a message tells the operator to stop the remaining processes by hand.
- **Empty selection.** `run_files` with no files prints a message and returns failure. Previously it raised from a zero-worker thread pool.
- **Lock errors.** Only `EACCES`, `EAGAIN` and `EDEADLK` mean the checkout is busy; other errors propagate. The refusal message calls the process id the last recorded owner.
- **Lock test.** The holder prints its own process id, because under a Windows venv redirector the `Popen` id differs.

## Review fix verification

- Script tests, run one file at a time: `test_test_runner.py` 13, `test_flutter_clash.py` 3, `test_asset_prime.py` 4, `test_run_lock.py` 4, `test_process_tree.py` 6, `test_flutter_assumptions.py` 3; 33 passed, 0 failed. These counts supersede the hardening counts above.

## Known limitations

- Every `flutter test` process copies `NativeAssetsManifest.json` into `build/unit_test_assets`. A clash on that copy is left to the single retry.
- An asset or `pubspec.yaml` edit during a run makes the shared bundle stale again. A `flutter test` started outside the runner is not coordinated with it.
- Flutter processes that outlive a killed runner hold no lock.
- The POSIX kill path is tested with mocked `ps` and signals only; it is unverified on a real POSIX system. A descendant whose parent already exited is not found.
- `scripts/modules/test_runner.py` exceeds the project limits of 200 lines per file, 20 lines per function (`_run_batch` among others) and 3 parameters per function (`_spawn`, `_watchdog`).
- A surviving process that holds the output pipe after a watchdog kill is reported, not killed; the run waits until it is stopped by hand.
- Discarded first-attempt output is printed only by the final report, so an interrupted or crashed run does not show it.
- A lock error other than contention propagates as an unhandled `OSError` from `run_files`.
- The lock file keeps the previous process id after release; for a moment after a new runner takes the lock, a refusal can name the previous one.
- The lock test is unverified under a Windows venv redirector. The contention error numbers are tested with injected errors on Windows only.
- Collision matching is verified with scripted text, not against a reproduced collision.
- Asset priming and the runner lock are unverified in a run with real `flutter test` processes. A full publish test run is unverified.
