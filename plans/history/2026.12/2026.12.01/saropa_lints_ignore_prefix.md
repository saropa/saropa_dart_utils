# saropa_lints ignore comment prefixes

Many `// ignore` and `// ignore_for_file` comments named saropa_lints rules without the `saropa_lints/` plugin prefix, and some named rule ids that the package no longer registers or used a hyphenated or single-dash form. Such comments did not state a valid plugin suppression for the diagnostics they were written to silence.

## What changed

Commit range `518678c..89d8a0d` (4 commits, 51 files, 89 lines replaced). All changes are in comments, either standalone or trailing.

- saropa_lints rule ids received the `saropa_lints/` prefix in `lib/`, `test/`, and `tool/suggest_saropa_utils.dart`. The core lint `avoid_print` stayed unprefixed.
- `avoid_debug_print` was replaced by `avoid_unguarded_debug`, and the reason text now says the output also prints in release builds.
- `require_future_error_handling` was replaced by `avoid_uncaught_future_errors`.
- `prefer_named_boolean_parameters` in `lib/collections/trie_utils.dart` was replaced by `avoid_positional_boolean_parameters_with_fix`.
- Hyphenated ids in tests and ` - ` reason separators were normalized to underscores and ` -- `.

## Verification performed

### Rule ids

Ignore comments in all `.dart` files at commit `89d8a0d` (207 matching lines) were compared with the `LintCode` names in saropa_lints 17.9.0.

- Every `saropa_lints/`-prefixed id is a registered name.
- No unprefixed id is an exact registered name.
- The remaining unprefixed entries are SDK analyzer or core lint names, plus one prose match in `lib/collections/lru_lfu_cache_utils.dart:4`. One of them, at `lib/bool/bool_sort_extensions.dart:39`, targets the wrong rule (see below).

### Static analysis

`dart analyze` was run on 95 files: the 51 changed files plus the test files named after changed source files. No `pub get` was run. The command was run under `timeout 580` after a free-memory check with a 4 GB threshold.

```
timeout 580 dart analyze <95 files>
No issues found!
exit=0
```

`analysis_options.yaml` has the saropa_lints `plugins:` block commented out (the disabled block begins at line 81). This run therefore did not exercise any saropa_lints diagnostic and does not show that any changed ignore comment suppresses anything. The file also excludes `tool/**`.

### Tests

No tests were executed. Test files were located by searching for the changed file names, and the changed lines were audited by inspection. The changes are comment-only.

## Open findings

No fixes were applied.

| Location | Finding |
|----------|---------|
| `lib/bool/bool_sort_extensions.dart:39` | The comment names `avoid_positional_boolean_parameters`, which `analysis_options.yaml` disables as a core lint. The saropa rule is `avoid_positional_boolean_parameters_with_fix`, so it stays unsuppressed on `compareTo(bool other)` when the plugin or scan runs. This predates the range. |
| `lib/collections/trie_utils.dart:97` | The replacement ignore suppresses nothing: the rule returns early for setters. |
| `lib/double/double_iterable_extensions.dart:58` and `:94`, `lib/int/int_iterable_extensions.dart:28` and `:64`, `lib/iterable/iterable_extensions.dart:38` and `:74`, `lib/enum/enum_iterable_extensions.dart:25`, `lib/list/unique_list_extensions.dart:48`, `lib/map/map_extensions.dart:206` | `avoid_uncaught_future_errors` reports only Future-typed method-call statements. These synchronous `Map` calls are not reported, so the ignores are dead and would hide a real warning if a call began returning a Future. |
| `lib/json/json_utils.dart:36`, `:93`, `:172`, `:195`; `lib/base64/base64_utils.dart:56`, `:101` | Unguarded `debugPrint` of the exception runs in release builds. A `FormatException` can include an excerpt of the input, which can place user data in device logs. This predates the range; the new reason text records release printing as intended. |

## Unverified

- No saropa_lints plugin or scan run was performed, before or after the change.
- Whether saropa_lints 17.9.0 is the version the project resolves was not checked. Access to `.dart_tool/package_config.json` was denied.
- Whether each ignored rule fires at its site was checked only for the cases listed under open findings and the `debugPrint` replacements.
- The `saropa_lints/` prefix and `--` reason forms were not exercised against the analyzer plugin's ignore parser.
- Tests were not executed.

## Later work

Added after the sections above, which cover only the prefix commits up to `89d8a0d`.

- Commit `0628128` removed 133 stale `saropa_lints` ignore comments.
- Commit `c7f3f5a` disabled three lint rules that conflict with project policy, covering 13 ignores.
- Commit `0493244` made 27 code fixes behind actionable ignores, including replacing `debugPrint` with `log()` from `dart:developer`.

### Verification of the later work

- `dart analyze` was clean on the changed files.
- A resolved `saropa_lints` scan reported none of the removed rules.
- `flutter test` on the matching test files: 1460 passed, 2 skipped.
- The unresolved fast-mode scan still reports some of the removed rules: 5 of the deleted entries, plus `avoid_stack_trace_in_production` at 8 `log()` calls.

### Upstream reports

10 false-positive bug reports were filed in the `saropa_lints` repository (commit `94fdd62e1`).
