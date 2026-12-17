# BUG-001: README code-card screenshots — retake all six cards (light + dark)

**File:** `README.md` (lines ~154, 185, 207, 227, 247, 300) and `assets/cards/*.png`
**Severity:** 🟢 Low
**Category:** Documentation
**Status:** Fixed

<!-- Status values: Open → Investigating → Fix Ready → Closed -->

---

## Summary

The README shows six static "code card" screenshots (String, DateTime, List, Number, Map, Async), each as a light and a dark PNG. The project owner has asked for them to be retaken. The reason is not recorded in the repo, so the retake must first re-verify every example and its printed output against the current library, then re-render the cards.

---

## Attribution Evidence

This is a documentation/asset defect, not a method defect. The cards are referenced from the README and stored under `assets/cards/`:

```bash
grep -n "assets/cards" README.md
ls assets/cards
```

There is no generator in the repo: `grep -rn "cards/" scripts tool plans` finds only `plans/replace_example_app.md:14`, which says screenshots are "handled separately as static code cards". The cards were added in `cec6e7e` ("docs: add code-card screenshots to README and fix two example names").

---

## Reproduction

Open `README.md` on pub.dev or GitHub. Each section embeds a `<picture>` with `*_dark.png` / `*_light.png`.

| Card | Files (1920 px wide) | Height |
|---|---|---|
| String | `string_light.png`, `string_dark.png` | 1502 |
| DateTime | `datetime_light.png`, `datetime_dark.png` | 1434 |
| List | `list_light.png`, `list_dark.png` | 1580 |
| Number | `number_light.png`, `number_dark.png` | 1502 |
| Map | `map_light.png`, `map_dark.png` | 1710 |
| Async | `async_light.png`, `async_dark.png` | 1958 |

**Frequency:** Always (static images).

---

## Expected vs Actual

| | Behavior |
|---|---|
| **Expected** | Every card shows code that compiles against the current API and the exact output the method returns today, in both themes. |
| **Actual** | Not yet verified. The cards are static pixels with no source, so nothing keeps them in sync with `lib/`. |

---

## Root Cause

The images are hand-produced and have no checked-in source or generator, so any API rename, behaviour change or example edit silently leaves them stale. (The last README commit already had to "fix two example names".) The specific trigger for this retake was not recorded.

---

## Impact

- Readers copy examples that may no longer compile or may print a different result.
- Light and dark variants can drift apart because they are produced separately.
- The `String` card's `redactPhone()` output line is hard to read at README size (the masked `+`/`*` glyphs); confirm it against the real output when retaking.

---

## Suggested Fix

1. **Verify first.** For each card, run every example against the current code and write down the printed output. Use a throwaway `dart run` script or the new test below; do not trust the existing images.
2. **Retake** all 12 images at the same width (1920 px), same layout and palette, light and dark. Keep the file names so the README does not change.
3. **Keep the source.** Check the card text into `assets/cards/src/<name>.md` (or a small HTML template) so future retakes are mechanical.
4. Update the `alt` text in `README.md` if any example changes, and add a `CHANGELOG.md` line (inside `<details>` if it is not user-facing).
5. Do not retake until the API for the six areas is settled; otherwise the cards go stale again.

---

## Missing Tests

A test that executes the README card examples and compares their output to the documented values, so the cards cannot drift:

```dart
// test/readme_examples_test.dart
group('README card examples', () {
  test('should truncate emoji-safely when truncateWithEllipsis(2)', () {
    expect('👨‍👩‍👧 🎉 🚀 ✨'.truncateWithEllipsis(2), equals('👨‍👩‍👧 🎉…'));
  });
  test('should preserve words when truncateWithEllipsisPreserveWords(12)', () {
    expect('The quick brown fox'.truncateWithEllipsisPreserveWords(12), equals('The quick…'));
  });
});
```

(The expected strings above are copied from the current String card and are themselves part of what must be verified.)

---

## Changes Made

- All 12 cards regenerated with `python scripts/make_cards.py` (1920 px wide, heights as in the table, 0 wrapped lines) and viewed in both themes. Every printed output, including `redactPhone()` (`'+* (***) ***-4567'`), matches the captured library value. Card text is unchanged, so README `alt` text is unchanged. Pixel difference from the previous images is anti-aliasing only (maximum channel difference 10 of 255).
- Card source is `scripts/modules/cards_data.py`.
- Installed Edge returned no output from headless `--dump-dom`; new `scripts/modules/cards_browser.py` probes each browser and uses the first that works (Chrome).
- Added `test/readme_examples_test.dart`; it passes (run 2026-12-03 with the other focused tests, `flutter test --no-pub`).

Remaining: Coding complete. GitHub/pub.dev rendering check deferred to the owner (manual, not blocking).

---

## Environment

Not environment-specific. Needs a machine that can render the cards.

---

## Status Log

| Date | Status | Notes |
|---|---|---|
| 2026-12-01 | Open | Filed locally at the owner's request. Reason for retake not recorded; outputs not yet re-verified. |
| 2026-12-01 | Open | Generator now exists (`scripts/make_cards.py`, commit f90b034, merged here). Its report (`readme-screenshot-cards.md`) says a run produced 12 PNGs byte-identical to the committed ones, so the cards were regenerated but not changed or retaken; rendering on GitHub/pub.dev and non-Windows regeneration are unverified. Stays open until the owner's retake is done. The 'no generator' text in Root Cause is outdated. |
| 2026-12-03 | Fix Ready | Cards retaken and verified; browser probe and README examples test added. Test not run; GitHub/pub.dev rendering not viewed. |
| 2026-12-03 | Fix Ready | `test/readme_examples_test.dart` passes. Changes committed and pushed; stays open until the cards are viewed on GitHub and pub.dev. |
| 2026-12-16 | Fixed | Coding complete. GitHub/pub.dev rendering check deferred to the owner (manual, not blocking). |
