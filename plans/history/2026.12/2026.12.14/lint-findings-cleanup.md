# Lint findings cleanup

Resolved or documented a batch of saropa_lints and ESLint findings across Dart library code, tests and the VS Code extension CLI helpers. Review of the four commits found two defects (an unprefixed lint ignore name and a stale test mock after a signature change), both fixed.

## Changes

- `lib/base64/gzip_codec_stub.dart`: `function_always_returns_null` suppressed on `gzipEncode` and `gzipDecode`; the nullable return is the shared contract with the io implementation and signals "gzip unavailable".
- `lib/datetime/period_split_utils.dart`: `avoid_datetime_constructor_unvalidated` added to the four existing targeted ignores; month and day-0 rollover is the documented behavior.
- `extension/src/cli/cli-build.ts`: `step()` takes a `StepOptions` object (ESLint max-params). Both call sites updated.
- `extension/src/cli/cli-node.ts`: `execStreaming()` takes an exported `ExecStreamingOptions` object.
- `extension/src/cli/cli-build-offer.ts`, `cli-verify-launch.ts`: call sites updated to the options object. No other call sites exist.
- `lib/json/json_type_utils.dart`: comment reworded so it no longer reads as commented-out code.
- `lib/list/list_string_extensions.dart`: `commonPrefix` and `commonSuffix` use `.first` behind the existing `isEmpty` guard; behavior unchanged.
- `lib/parsing/parsing_more_utils.dart`: `isValidIpv4` uses `int.tryParse` with a rejecting fallback.
- `lib/url/url_extensions.dart`: `removeQuery` uses `Uri.tryParse` with fallback to the fragment-less URI. Review fix: the `require_url_validation` ignore now carries the `saropa_lints/` prefix used by every other ignore in the repo.
- Tests: `equals()` matchers in three iterable tests; new octet-boundary tests in the parsing tests and relative, mailto and empty-query tests in the URL tests.
- `extension/src/test/helpers/cli-manager-harness.ts` (review fix): the `execStreaming` mock now adapts the options object to positional arguments, so existing assertions on `launch.mock.calls[..][1]` and `a[4]` stay valid.

## Verification

- `dart analyze` clean on touched Dart files.
- Focused tests passed: 223 parsing/url, 137 iterable/list/json, 12 datetime/gzip, 32 TypeScript tests.
- ESLint and `tsc` clean.
- After the review fixes: 24 tests passed across `cli-manager-fallback`, `cli-manager-verify`, `cli-manager-rejected-build` and `cli-manager-download`; `tsc` and ESLint clean on the harness.
