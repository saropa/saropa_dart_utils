# README screenshot cards and example fixes

**Status:** Work done; verification items under "Open items" remain UNVERIFIED.

## Summary

The README had no screenshots, and the example app is a counter that calls nothing from the library. Two README examples named APIs that do not exist (`unique()` and `AsyncSemaphore`).

## Changes

- Commit `6ff65ae`: added `plans/replace_example_app.md`, a plan to replace the counter example app. No example files changed. The plan is not complete and stays active in `plans/`.
- Commit `cec6e7e`:
  - Added dark and light code cards in `assets/cards/` for String, DateTime, List, Number, Map and Async, shown under the matching README sections.
  - Added `/assets/cards/` to `.pubignore`; the README loads the images from GitHub by absolute URL.
  - Replaced `unique()` with `toUnique()` and `AsyncSemaphore` with `AsyncSemaphoreUtils` in README examples.
  - Added one `CHANGELOG.md` bullet.
- Follow-up fix: the "Safe API response handling" tags line used `.cast<String>().toUnique()`, which throws `TypeError` when the list holds null or a non-string. It now uses `.whereType<String>().toUnique()`. The existing changelog bullet remains accurate, so no bullet was added.

## Verification

- Temporary harness in `D:\tmp\readme_harness` with a path dependency on the package, run with `flutter pub get` then `flutter test --no-pub`: 5 of 5 tests passed.
  - Tags line with `['a', null, 1, 'b', 'a']` returned `['a', 'b']`.
  - Tags line with the key absent returned an empty list.
  - `[1, 2, 2, 3].toUnique()` returned `[1, 2, 3]`.
  - `AsyncSemaphoreUtils(2).run(...)` returned the callback result.
- Test audit: no test under `test/` reads or depends on `README.md`, `.pubignore`, `assets/cards` or the changelog. The only match is a comment in `test/barrel_exports_test.dart`. No project tests were run.

## Follow-up: README hardening and generator move

- All nine listed README errors were fixed against `lib/`: `addNotNull`, `countTrue`/`anyTrue` (no `allTrue`/`allFalse` exists), `isCaseSensitive`, `255.intToHex()` and `'FF'.hexToInt()`, `CommonRandom(42).nextInt(10)` and `CommonRandom().nextDouble()`, `firstCharacter()`, a `Map<String, dynamic>` cast before `getChildString`, the `pluralize` comment, and the `truncateWithEllipsis(10)` comment (`"Long text …"`). Further fixes found by running the blocks: `notNullOrEmpty` is `isNotNullOrEmpty`, `generateDayList(7)` comment now reads "7 days, starting today", and the `formatMap()` line now assigns its result.
- Every README Dart block was compiled and run in a temporary harness (`D:\tmp\readme_harden_harness`, path dependency, `flutter test --no-pub`): 14 of 14 tests passed, and each output comment matched the printed value. Not runnable as a value check: `debouncedSearch()` (returns void), the import-only blocks, and blocks that need app context (they ran with stub values for `user`, `response`, `cart`, `http`).
- The card generator now lives at `scripts/make_cards.py` with `scripts/modules/cards_data.py` and `scripts/modules/cards_render.py`. Paths derive from the repo location, work files go to the system temp directory, output goes to `assets/cards/`. `/scripts/` is already in `.pubignore`, so it stays out of the package. Rerun: `python scripts/make_cards.py` from the repo root (needs Flutter, Edge or Chrome, Pillow).
- A run produced 12 PNGs byte-identical to the committed ones (`git status` shows no change under `assets/`).

## Generator hardening

- A failed or empty headless-browser run (`--dump-dom` without measurements, or `--screenshot` exiting non-zero) now exits with the browser's exit code, stdout and stderr.
- Any card reporting wrapped code lines fails the run, naming the card, before anything is copied into `assets/cards/`.
- Trailing-comment split ignores `//` inside quoted strings (`split_comment` in `scripts/modules/cards_render.py`, reusing the comment token regex). Throwaway check passed for `'a //b'.foo(); // note`.
- Regeneration is verified on Windows only. The cards use Cascadia Code, Consolas and Segoe UI; other platforms fall back to different fonts and change the images.

## Open items (UNVERIFIED)

- [ ] Rendering of the cards on GitHub and pub.dev has not been viewed.
- [ ] Exclusion of `assets/cards/` from the publish archive is untested in a real archive.
- [ ] No project tests were executed.
- [ ] Regeneration on non-Windows platforms is untested.
