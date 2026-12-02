# Scanner tryParse migration

## Defect

`int.parse`, `double.parse` and `DateTime.parse` throw `FormatException` on malformed or overflowing input, and the scanner called them on external data (ps/proc output, regex captures, persisted JSON, CLI flags). The lint `prefer_try_parse_for_dynamic_data` flags each of these call sites.

## Changes

- Replaced `int/double/DateTime.parse` with `tryParse` across `tool/scanner/{lib/src,bench,corpus,tool}` (41 files, commit 075352c).
- Added `tool/scanner/lib/src/round_to.dart` (`roundTo(value, digits)`): `double.tryParse(value.toStringAsFixed(digits)) ?? value`; replaces inline `double.parse(x.toStringAsFixed(n))` in coexist.dart, runner.dart and others.
- Added `tool/scanner/bench/src/cli_args.dart` (`parseIntArg`, `parseDoubleArg`): trimmed, strict flag parsing with optional fallback.
- Added tests: `tool/scanner/test/round_to_test.dart`, `tool/scanner/test/bench/cli_args_test.dart`, `test/governor/sampler_vmstat_test.dart`, `test/verify/rss_limit_test.dart`, `test/match/regex_quantifier_overflow_test.dart`.

## Fallback decisions

Fallback applies only when the input is absent; present-but-corrupt input fails loudly or reports unknown.

- Corrupt persisted data fails loudly: lease `startedAt` and util_model `lits` keys throw `FormatException` with a message, the same exception type as before. A malformed `h<N>` entry in the unifier rollback log throws `StateError` (internal-state corruption; skipping it would leave a stale hole binding).
- Sampler `parseVmStat`: header absent -> 4096 page size; header matched but unparseable (overflow) -> null (unknown), not a guessed page size.
- Other regex captures that overflow `int` skip or fall back: coexist ps lines are skipped, quantifier bounds leave the quantifier unapplied, param_opt rules do not apply, git_session version returns the `(0, 0, 0)` sentinel, /proc stat fields yield null.
- exec_sandbox RSS parsing was extracted to the pure function `rssExceedsLimit(status, maxRssBytes)`: absent or unparseable `VmRSS` means no reading (no kill); a valid figure over the limit kills.
- CLI args (`parseIntArg`/`parseDoubleArg`): throw `ArgumentError` naming the flag and quoting the value when present but non-numeric, even with a fallback; the fallback is used only when the flag is absent. ulf_command `_intOpt` throws `FormatException('--name must be an integer')`.
- Helpers trim surrounding whitespace before parsing.

## Review fixes

- All 11 `roundTo` call sites (graph, wow_search, wow_stats, coexist, lib_matcher, merge, runner, delta, adoption_score, impact, reverse_suggest) were read: every argument is a `double` (or `num` converted with `.toDouble()`), and adoption_score keeps its nullable `percent == null ? null : roundTo(percent!, 1)` path. No mismatch.
- Import order of `round_to.dart` corrected in the files that import it.

## Test audit

No existing assertion pins the changed exception messages, lease `startedAt`, util_model `lits` keys, or `ulf_command` option parsing. Existing `throwsFormatException` assertions (adaptive_test parseJobs, system_test PriorityLevel.parse) cover code not changed by the migration. No assertion required modification.

## Test results

Command (from `tool/scanner`): `dart test` over round_to_test, bench/cli_args_test, governor/{adaptive,heartbeat_token,lock,scan_wiring,system}_test, provenance/git_test, verify/verify_coverage_test, security/exec_security_test, platform/sandbox_env_test, match/matcher_defects_test, assure/assure_test, libmatch/{libmatch,ulf_candidates}_test, ulf/ulf_test, cli_core/version_libmatch_test, models_test.

Result: +94 passed, 10 skipped, 5 failed. The two new test files passed in full.

- 4 files failed to load (scan_wiring_test, libmatch_test, matcher_defects_test, models_test): working-tree syntax errors in uncommitted edits to `lib/src/provenance/comments.dart`, `lib/src/report/report.dart`, `lib/src/metrics/function_metrics.dart`, `lib/src/fix/fix_types.dart`, `lib/src/tests_delta/util_index.dart` and `lib/src/provenance/manifest.dart` (for example `jsonReq<Map<String>(f, 'fix'), dynamic>`). HEAD does not contain these.
- 1 failed: `governor/system_test.dart` "governor overhead ... well under 50 ms": expected < 50, actual 1745 ms (reproduced on isolated rerun; the other 12 tests in that file passed). Cause unverified.

## Review-fix test results

Command (from `tool/scanner`): `dart test` over sampler_vmstat_test, rss_limit_test, regex_quantifier_overflow_test, bench/cli_args_test, round_to_test. Result: +31 passed, 0 failed.

- sampler_vmstat_test: valid page size, overflow -> null, no header -> 4096.
- rss_limit_test: over limit -> kill, under limit and overflow and absent line -> no kill.
- regex_quantifier_overflow_test: `{99999999999999999999}` is not applied as a quantifier; `{2,3}` still is (via `hasRiskyRegexShape`).

## Verified / unverified

Verified: the five test files above; `roundTo` call-site types.

Unverified:
- Unifier rollback `StateError`: `_State` is private and the malformed log entry cannot be produced through the public API; no test exists.
- 4 test files (scan_wiring_test, libmatch_test, matcher_defects_test, models_test) cannot load because of unrelated working-tree syntax errors; their results are unknown.
- `governor/system_test.dart` overhead test (expected < 50 ms, actual 1745 ms): cause unexplained.
