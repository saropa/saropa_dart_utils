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

## Planted opportunities (37 findings shown, 41 with `--all`; default config)

* (a) Catalog idioms (most in `lib/`, 5 in `test/` + `example/`; the numbers below drop the hidden low-confidence ones, see (g)):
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
  `isSameCalendarDay` in `lib/utils/local_helpers.dart` (both are flagged by
  the idiom rules inside their bodies). `saropa_scan helpers --root demo` does not
  report them yet (it prints "No redundant helpers found"); that is a known gap.
* (c) Duplicate cluster: `renderOrders` / `renderInvoices` / `renderRefunds`
  (21 lines each, only the column name, threshold and label differ) in
  `lib/reports/report_*.dart`. `dupes` also reports a second, small cluster of
  the repeated same-day comparison expression (`isSameDay` pattern).
* (d) Negatives (11): one-sided lowercase `contains`, appended-suffix lookalike of
  `ensurePrefix`, `replaceAll(x, '*')`, `first` instead of `last`, `map` that keeps
  keys, same-month compare, next-midnight, Friday/Saturday weekend, `int.tryParse`,
  clamp to 1, and a custom `Stack` class in `lib/core/containers.dart`
  (that last one is still a scanner false positive without `--resolve`:
  `lib/core/containers.dart:18` is reported as `list.lastOrNull`; see
  `test/e2e/KNOWN_ISSUES.md` #1. With `--resolve` the analyzer sees that `Stack`
  is not a list and drops it, but that needs `dart pub get`, which the demo
  cannot do without Flutter).
* (e) Suppressed (3): `lastUser`, `shout`, `requireName` in
  `user_repository.dart` / `validators.dart` (previous-line, same-line bare, and
  rule-specific forms).
* (f) Low priority: `test/user_test.dart` and `example/main.dart` (5 findings).
  `saropa_scan.yaml` uses `lowPriorityMode: normal` with
  `lowPriority: [test/**, example/**]`, so by default they are full-strength;
  `--low-priority low` demotes them (confidence x0.5, safe fixes become review),
  which pushes most of them under the 0.5 display threshold (they are hidden and
  counted), and `--low-priority skip` does not scan them at all.
* (g) Hidden by default: four findings with confidence below 0.5 (`string.orEmpty`
  x2, `list.addNotNull` x2) appear only with `--all`.

## Commands and expected output

Captured on 2026-12-01 with a compiled executable (`saropa_scan` below stands for it; use
`dart run bin/saropa_scan.dart` from `tool/scanner` to run from source). Paths are relative to
`tool/scanner`; run everything on a **copy** (`cp -r demo /tmp/demo`), because every run writes
`.saropa_scan/` and `fix` rewrites files in place.

```
saropa_scan scan demo
  # 37 findings in 12 files (15 scanned), 4 hidden low-confidence (--all to show), 37 fixable, ...  exit 1
  # (14 of the 37 are [fix:safe], the rest [fix:review])
saropa_scan scan demo --all                         # 41 findings in 12 files, exit 1
saropa_scan scan demo --fail-on warning             # same 37 findings printed, exit 0 (all demo findings are info)
saropa_scan scan demo --low-priority low            # 33 findings in 10 files, 8 hidden (test/example demoted), exit 1
saropa_scan scan demo --low-priority skip           # 33 findings in 10 files (13 scanned), exit 1
saropa_scan scan demo -f sarif -o out.sarif
saropa_scan fix demo --dry-run                      # diff on stdout; "Would apply 14 fix(es) in 9 file(s); 27 skipped."
saropa_scan fix demo                                # applies those 14 (safe tier); re-scan: 23 findings left (+4 hidden)
saropa_scan fix demo --undo                         # restores the previous state ("Undone.")
saropa_scan fix demo --safety review                # "Applied 41 fix(es) in 12 file(s); 0 skipped."; re-scan: 0 findings, exit 0
saropa_scan dupes demo                              # 6 findings: the 3-file render cluster + a small expression cluster, exit 1
saropa_scan doctor --root demo                      # environment, catalog, config, excludes, cache report
saropa_scan stats demo                              # "Adoption 0.0%  [0 adopted, 41 still replaceable]" before fixing
```

Notes:

- Applied fixes leave a comment above each changed line, for example
  `// saropa_scan: string.ensurePrefix (was: path.startsWith('/') ? path : '/' + path) [71d4a60]`
  (`saropa_scan comments strip demo` removes them; `--comment off` never writes them).
- The 14 safe fixes are `datetime.isSameDay` (3), `iterable.countWhere` (3), `iterable.none` (2),
  `list.lastOrNull` (2), `string.containsIgnoreCase` (2), `string.ensurePrefix`, `string.ensureSuffix`.
  A `safe` rule only stays safe when `verification.json` proves it (see the README, Safety model).
- With git: `git init` the copy, commit, then `saropa_scan fix demo --commit-per rule --branch auto`
  makes one commit per rule on a `saropa-scan/<timestamp>` branch (7 commits for the safe tier);
  `verify-provenance --root demo` and `revert --rule <id> --root demo` work on them.
- The compiled executable and `dart run` give the same findings for the demo; the catalog hash in the
  summary line (`#8d4bcbc4` at the time of writing) tells you which catalog copy was used.

Run the end-to-end tests with `dart test test/e2e`; regenerate goldens with
`UPDATE_GOLDEN=1 dart test test/e2e`. The catalog is read live, so adding or
changing rules can change the goldens; review the diff, then regenerate. The numbers in this file were captured on 2026-12-01 and change when rules or demo code change; if they
disagree with a fresh run, trust the run and update this file.
