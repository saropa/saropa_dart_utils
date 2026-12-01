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

## Planted opportunities (39 findings shown, 43 with `--all`; default config)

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
  the idiom rules inside their bodies), plus `sameDay` in `lib/dates/date_helpers.dart`.
  `saropa_scan helpers --root demo` reports 3 redundant helpers.
* (b2) Copies of util members: `lib/utils/copied_utils.dart` holds `removeHtmlComments`
  (caught by the catalog rule `string.removeAll`) and `uniqueBy`, a copy of
  `distinctBy` that no catalog rule covers; the library match finds it
  (`lib.iterable.distinctBy`, `safe`, proven by an inlining round trip). `saropa_scan libmatch demo` runs just that stage.
* (c) Duplicate cluster: `renderOrders` / `renderInvoices` / `renderRefunds`
  (21 lines each, only the column name, threshold and label differ) in
  `lib/reports/report_*.dart`. `dupes` reports this one cluster; the small
  same-day comparison expression cluster that older builds also printed is now
  removed by the noise filters (tiny expression clusters).
* (d) Negatives (11): one-sided lowercase `contains`, appended-suffix lookalike of
  `ensurePrefix`, `replaceAll(x, '*')`, `first` instead of `last`, `map` that keeps
  keys, same-month compare, next-midnight, Friday/Saturday weekend, `int.tryParse`,
  clamp to 1, and a custom `Stack` class in `lib/core/containers.dart`
  (that last one is still a scanner false positive in a default scan:
  `lib/core/containers.dart:18` is reported as `list.lastOrNull` with a `safe`
  fix; see `test/e2e/KNOWN_ISSUES.md` #1. `scan demo --resolve` drops it, with a
  warning that package types stay unresolved because the demo cannot run
  `dart pub get` without Flutter).
* (e) Suppressed (3): `lastUser`, `shout`, `requireName` in
  `user_repository.dart` / `validators.dart` (previous-line, same-line bare, and
  rule-specific forms).
* (f) Low priority: `test/user_test.dart` and `example/main.dart` (5 findings).
  `saropa_scan.yaml` uses `lowPriorityMode: normal` with
  `lowPriority: [test/**, example/**]`, so by default they are full-strength;
  `--low-priority low` demotes them (confidence x0.5, safe fixes become review),
  which pushes most of them under the 0.5 display threshold (they are hidden and
  counted), and `--low-priority skip` does not scan them at all.
* (g) Hidden by default: four findings with confidence below 0.5 appear only with
  `--all`. The demo has no `pubspec.lock`, so the footer says `saropa_dart_utils`
  is not a dependency and suggestions assume you adopt it.

## Commands and expected output

Captured on 2026-12-01 with a compiled executable (`saropa_scan` below stands for it; use
`dart run bin/saropa_scan.dart` from `tool/scanner` to run from source). Paths are relative to
`tool/scanner`; run everything on a **copy** (`cp -r demo /tmp/demo`), because every run writes
`.saropa_scan/` and `fix` rewrites files in place.

```
saropa_scan scan demo
  # 39 opportunities in 13 files (16 scanned), 4 hidden low-confidence (--all to show), 39 fixable, ... exit 1
  # footer: library match: 1 finding(s), 7 agreed with catalog rules, 1102 util members; 4 safe rules downgraded (unverified)
  # (17 of the 39 are [fix:safe], the rest [fix:review])
saropa_scan scan demo --all                         # 43 opportunities in 13 files, exit 1
saropa_scan scan demo --no-lib-match                # 38 (the distinctBy copy needs the library match)
saropa_scan scan demo --repeated                    # the 39 plus "1 repeated-code cluster worth extracting in 3 files"
saropa_scan scan demo --resolve --all               # 40: the custom Stack class is dropped
saropa_scan scan demo --lenient-verification        # same findings; the 4 unverified safe rules stay [fix:safe]
saropa_scan scan demo --fail-on warning             # same findings printed, exit 0 (all demo findings are info)
saropa_scan scan demo --low-priority low            # 35 in 11 files, 8 hidden (test/example demoted), exit 1
saropa_scan scan demo --low-priority skip           # 35 in 11 files (14 scanned), exit 1
saropa_scan scan demo -f sarif -o out.sarif
saropa_scan libmatch demo                           # 1 finding (distinctBy), 1 proven safe; 5 already covered by the catalog
saropa_scan dupes demo                              # 1 cluster: the 3-file render copies (--preset strict calls them near-duplicates)
saropa_scan fix demo --dry-run                      # diff on stdout; "Would apply 16 fix(es) in 9 file(s); 26 skipped."
saropa_scan fix demo                                # applies those 16 (safe tier); re-scan: 23 findings left (+4 hidden)
saropa_scan fix demo --undo                         # restores the previous state ("Undone.")
saropa_scan fix demo --safety review                # "Applied 42 fix(es) in 13 file(s); 0 skipped."; re-scan: 1 finding left (the distinctBy statement replacement is reported again)
saropa_scan doctor --root demo --json               # ok, 0 blockers, 2 warnings (SDK constraint vs the util package, no package_config.json); versions.* fields
saropa_scan explain demo/lib/formatting/text_format.dart:7   # which rule matched and why
saropa_scan stats demo                              # "Adoption 0.0%  [0 adopted, 42 still replaceable]" before fixing
saropa_scan search "capitalize first letter"        # capitalize, capitalizeWords, ... (needs CAPABILITIES.md; pass --capabilities outside the repo)
```

Notes:

- Applied fixes leave a comment above each changed line, for example
  `// saropa_scan: string.ensurePrefix (was: path.startsWith('/') ? path : '/' + path) [71d4a60]`
  (`saropa_scan comments strip demo` removes them; `--comment off` never writes them).
- The 16 safe fixes of `fix demo` are `datetime.isSameDay` (3), `iterable.countWhere` (3), `iterable.none` (2),
  `list.lastOrNull` (2), `string.containsIgnoreCase` (2), `datetime.isWeekend`, `datetime.startOfDay`, `string.ensurePrefix`, `string.ensureSuffix`.
  A `safe` rule only stays safe when `verification.json` proves it (see the README, Safety model).
- With git: `git init` the copy, commit, then `saropa_scan fix demo --commit-per rule --branch auto`
  makes one commit per rule on a `saropa-scan/<timestamp>` branch (9 commits for the safe tier;
  add `.saropa_scan/` to `.gitignore` and commit it first, since `--git` needs a clean tree);
  `verify-provenance --root demo` (reports `ok`) and `revert --rule <id> --root demo --dry-run` work on them.
- The compiled executable and `dart run` give the same findings for the demo; the catalog hash in the
  summary line (`#24e26015`, 543 rules, at the time of writing) tells you which catalog copy was used.

Run the end-to-end tests with `dart test test/e2e -P all` (they are tagged slow, so a plain `dart test` skips them); regenerate goldens with
`UPDATE_GOLDEN=1 dart test test/e2e -P all`. The catalog is read live, so adding or
changing rules can change the goldens; review the diff, then regenerate. The numbers in this file were captured on 2026-12-01 and change when rules or demo code change; if they
disagree with a fresh run, trust the run and update this file.
