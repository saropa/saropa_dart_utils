# Replace the example app

**Status: Open. Not started.** Plan only; no file under `example/` has changed.

## Goal

Replace the stock counter app in `example/` with a small, real usage example that calls
`saropa_dart_utils` methods. pub.dev uses `example/` for the Example tab and the package score.

Out of scope:

- A full showcase app.
- Removing `example/`.
- Screenshots. README and website screenshots are handled separately as static code cards
  generated outside this repo.

## Current state

Verified against the working tree:

- `example/lib/main.dart` is the Flutter counter template with the class and title strings
  partly renamed. It imports only `package:material_ui/material_ui.dart` and calls nothing from
  `saropa_dart_utils`.
- `example/pubspec.yaml` has **no `saropa_dart_utils` dependency**. Dependencies are `flutter`,
  `material_ui`, and `cupertino_icons`; dev dependencies are `flutter_test` and
  `very_good_analysis`. It still has `description: "A new Flutter project."`,
  `publish_to: "none"`, and the template comments.
- `example/analysis_options.yaml` includes `../analysis_options.yaml`, not `very_good_analysis`.
  The root `analysis_options.yaml` lists `example/**` under an exclude entry.
- Platform folders tracked in git: `android/`, `ios/`, `linux/`, `macos/`, `web/`, `windows/`.
- No `example/test/` directory. The only tracked test files are the template native stubs
  `ios/RunnerTests/RunnerTests.swift` and `macos/RunnerTests/RunnerTests.swift`.
- `example/README.md` exists and is the stock "A new Flutter project." text.
- No `example/example.md`.
- The root `.pubignore` keeps `example/` in the published package.

## Which file the Example tab shows

The two sources disagree on the order. Both were read while writing this plan.

| Source | Order (first match wins) | File picked from the current tree |
|--------|--------------------------|-----------------------------------|
| `pana`, `lib/src/maintenance.dart`, `exampleFileCandidates` on `master` | `example/README.md`, `example/example.md`, `example/lib/main.dart`, ... | `example/README.md` |
| <https://dart.dev/tools/pub/package-layout> | `example/example.md`, `example/lib/main.dart`, ..., `example/README.md` last | `example/lib/main.dart` |

**Unverified:** which file the live pub.dev page shows (the page was not opened), and whether
pub.dev runs the same `pana` revision as `master`.

Consequence: rewriting `main.dart` alone is not enough. Under the `pana` order the boilerplate
`README.md` takes precedence over it. Check the live Example tab before implementing.

## Proposed change

1. Add the library to `example/pubspec.yaml` as a path dependency:

   ```yaml
   dependencies:
     saropa_dart_utils:
       path: ../
   ```

2. Rewrite `example/lib/main.dart` as one screen that shows a short list of
   "call, input, result" rows. Import `package:saropa_dart_utils/saropa_dart_utils.dart`.
   Results come from real calls, not hard-coded strings.
3. Keep it readable as source, because pub.dev renders the file as text: one file, no state
   management, no navigation, no template comments.
4. Candidate methods, each confirmed present in `lib/` and its file exported by the barrel:

   | Method | Source file |
   |--------|-------------|
   | `truncateWithEllipsisPreserveWords` | `lib/string/string_extensions.dart` |
   | `capitalizeWords` | `lib/string/string_case_extensions.dart` |
   | `toIntNullable` | `lib/string/string_number_extensions.dart` |
   | `ordinal` | `lib/int/int_string_extensions.dart` |
   | `chunks` | `lib/iterable/iterable_extensions.dart` |
   | `addDays` | `lib/datetime/date_time_arithmetic_extensions.dart` |
   | `isWeekend` | `lib/datetime/date_time_bounds_extensions.dart` |

5. Replace the template text in `example/README.md` according to open decision 1.
6. Replace the template `description` and comments in `example/pubspec.yaml`.

## Files affected

| File | Change |
|------|--------|
| `example/lib/main.dart` | Rewrite |
| `example/pubspec.yaml` | Add path dependency; replace template description and comments |
| `example/README.md` | Rewrite or delete (open decision 1) |
| `CHANGELOG.md` | Add an entry when the change is made |

`example/pubspec.lock` is ignored by git and regenerates on `flutter pub get`.

## Open decisions

1. **`example/README.md`.** Recommended: delete it, so both orders above resolve to
   `example/lib/main.dart`. Alternative: rewrite it as the usage example shown on the tab.
   Deleting needs the maintainer's explicit approval.
2. **Platform folders.** Recommended: keep all six; this plan changes Dart code only.
   Alternative: trim to a subset, which also needs explicit approval.
3. **Smoke test.** Recommended: add `example/test/widget_test.dart` that pumps the app and
   asserts one computed result. Alternative: no test.
4. **Unused dev and runtime dependencies** (`very_good_analysis`, `cupertino_icons`).
   Recommended: remove both once a search of `example/` confirms no use. Alternative: leave them.
5. **Method list.** Recommended: the seven above. The maintainer can swap any of them.

## Acceptance criteria

- `example/pubspec.yaml` declares `saropa_dart_utils` by path.
- `example/lib/main.dart` imports the barrel and calls at least five library methods, with the
  displayed results computed from those calls.
- No counter code or Flutter template comments remain in `main.dart`.
- No "A new Flutter project." text remains in `example/`'s `pubspec.yaml` or `README.md`.
- `flutter pub get` succeeds in `example/`.
- Analysis of the example's Dart files reports no issues. Confirm the files were actually
  analyzed, given the `example/**` exclude in the root options.
- The app launches on at least one platform and shows every row.
- If decision 3 is accepted, the smoke test passes.
- `CHANGELOG.md` records the change.
- After the next publish, the pub.dev Example tab shows the new example.
