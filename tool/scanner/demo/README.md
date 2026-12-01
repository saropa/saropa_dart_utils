# saropa_scan demo project

A tiny Flutter-free "app" whose code is deliberately unidiomatic so every
`saropa_scan` feature has something to find. It is scanned, never built:
`saropa_dart_utils` still depends on the Flutter SDK, so `dart pub get` here
needs Flutter, and the scanner does not need it (it only parses).
The repo's `analysis_options.yaml` files exclude `tool/scanner/demo/**`.

Every planted spot carries a `// DEMO:` comment on the line above it:

| Marker | Meaning |
| --- | --- |
| `// DEMO: expect <ruleId>` | the next line must produce exactly that finding |
| `// DEMO: negative` | near-miss, must NOT be flagged |
| `// DEMO: suppressed` | would match, hidden by `// saropa_scan:ignore` |
| `// DEMO: dupe-cluster`, `// DEMO: redundant-helper` | for `dupes` / helper analysis |

`test/e2e/e2e_test.dart` derives its expectations from these markers and also
compares against `test/e2e/golden/`.

## Planted opportunities (39 findings, default config)

* (a) Catalog idioms, 34 in `lib/` and 5 in `test/` + `example/`:
  * string: `capitalize`, `containsIgnoreCase`, `ensurePrefix`, `ensureSuffix`,
    `removeAll`, `wordCount`, `orEmpty`, `isNumeric`, `isPalindrome`
    (`lib/formatting/text_format.dart`, `lib/models/user.dart`, `lib/validation/validators.dart`)
  * datetime: `isSameDay` (x3), `startOfDay`, `isWeekend`, `addDays`, `addHours`
    (`lib/dates/date_helpers.dart`, `lib/models/user.dart`, `lib/utils/local_helpers.dart`)
  * collections: `lastOrNull`, `countWhere`, `none`, `whereNotNull`, `addNotNull`,
    `takeLast`, `flatten`, `sumBy`, `containsAll`, `nullIfEmpty`, `list.orEmpty`, `map.invert`
    (`lib/data/user_repository.dart`, `lib/collections/*.dart`, `lib/validation/validators.dart`)
  * num: `percentageOf`, `isInteger`, `lerp` (`lib/numbers/num_helpers.dart`)
* (b) Project-local helpers reimplementing utils: `upperFirst` and
  `isSameCalendarDay` in `lib/utils/local_helpers.dart` (both are also flagged by
  the idiom rules inside their bodies).
* (c) Duplicate cluster: `renderOrders` / `renderInvoices` / `renderRefunds`
  (21 lines each, only the column name, threshold and label differ) in
  `lib/reports/report_*.dart`.
* (d) Negatives (11): one-sided lowercase `contains`, appended-suffix lookalike of
  `ensurePrefix`, `replaceAll(x, '*')`, `first` instead of `last`, `map` that keeps
  keys, same-month compare, next-midnight, Friday/Saturday weekend, `int.tryParse`,
  clamp to 1, and a custom `Stack` class in `lib/core/containers.dart`
  (that last one is currently a scanner false positive: `test/e2e/KNOWN_ISSUES.md` #1;
  e2e copies exclude that file from goldens and cover it in a skipped test).
* (e) Suppressed (3): `lastUser`, `shout`, `requireName` in
  `user_repository.dart` / `validators.dart` (previous-line, same-line bare, and
  rule-specific forms).
* (f) Low priority: `test/user_test.dart` and `example/main.dart` (5 findings).
  `saropa_scan.yaml` uses `lowPriorityMode: normal` with
  `lowPriority: [test/**, example/**]`, so by default they are full-strength;
  `--low-priority low` demotes them (confidence x0.5, "(low priority...)" in the
  message, safe fixes become review) and `--low-priority skip` drops them.

## Commands and expected output

```
dart run saropa_scan scan demo                      # 39 finding(s) in 15 file(s)... exit 1
dart run saropa_scan scan demo --fail-on warning    # exit 0 (all demo findings are info)
dart run saropa_scan scan demo --low-priority low   # same 39, test/example demoted
dart run saropa_scan scan demo -f sarif -o out.sarif
dart run saropa_scan fix demo --dry-run             # safe tier: 15 fixes in 8 files (diff on stdout)
dart run saropa_scan fix demo --safety review       # all fixes; re-scan is clean (exit 0)
dart run saropa_scan fix demo --undo                # restore the previous state
dart run saropa_scan dupes demo                     # 1 cluster, 3 occurrences, extract `sharedRender`
```

Work on a copy when trying `fix`: it rewrites files in place (undo is available
via `.saropa_scan/undo`). Every run writes `.saropa_scan/` (git-ignore it).

Run the end-to-end tests with `dart test test/e2e`; regenerate goldens with
`UPDATE_GOLDEN=1 dart test test/e2e`. The catalog is read live, so adding or
changing rules can change the goldens; review the diff, then regenerate.
