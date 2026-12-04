# BUG-035: `capitalize()` and related `String` helpers — code-unit indexes mixed with grapheme indexes; `endsWithAny()` only compares the last grapheme

**File:** `lib/string/string_case_extensions.dart`, `lib/string/string_manipulation_extensions.dart`, `lib/string/string_analysis_extensions.dart`
**Severity:** 🔴 High
**Category:** Data Loss / Edge Case
**Status:** Closed

---

## Summary

`substringSafe` counts grapheme clusters. Several callers combine it with `this[0]` or `indexOf` / `lastIndexOf`, which count UTF-16 code units, so emoji and combining marks are split or text is dropped. Separately, `endsWithAny` compares only the last grapheme with each entry, so a longer suffix never matches.

---

## Attribution Evidence

```bash
grep -rn "this\[0\]\|getEverythingBefore\|getEverythingAfter\|endsWithAny" lib/string/
# string_case_extensions.dart: lowerCaseFirstChar (140), upperCaseFirstChar (157), titleCase (174), capitalize (256)
# string_manipulation_extensions.dart: getEverythingBefore (~404), getEverythingAfter (414), getEverythingAfterLast (424)
# string_analysis_extensions.dart: endsWithAny (245)
```

---

## Reproduction

```dart
'👋ab'.capitalize();            // ACTUAL: lone high surrogate + 'ab'  EXPECTED: '👋ab'
'éa'.capitalize();        // ACTUAL: 'Ea' (accent dropped)       EXPECTED: 'Éa'
'👋a-b'.getEverythingBefore('-');    // ACTUAL: '👋a-'  EXPECTED: '👋a'
'👋a-b'.getEverythingAfter('-');     // ACTUAL: ''      EXPECTED: 'b'
'👋a-b'.getEverythingAfterLast('-'); // ACTUAL: ''      EXPECTED: 'b'
'file.dart'.endsWithAny(<String>['.dart']); // ACTUAL: false
```

**Frequency:** Always, for the input classes shown.

---

## Root Cause

- `capitalize`, `titleCase`, `lowerCaseFirstChar`, `upperCaseFirstChar`: `this[0]` is one code unit, `substringSafe(1)` skips one whole grapheme. The rest of the first grapheme is lost.
- `getEverythingBefore` / `After` / `AfterLast`: a code-unit offset from `indexOf` / `lastIndexOf` is passed to the grapheme-indexed `substringSafe`.
- `endsWithAny`: `find.any((e) => e == last(1))`. The dartdoc says "ends with any character in [find]", but the parameter is `List<String>` and longer entries are silently never matched.

---

## Impact

Silent text corruption for names or messages containing emoji or decomposed accents.

---

## Suggested Fix

- Take the first character as a grapheme (`characters.first`).
- Use `substring` with code-unit offsets in the `getEverything*` helpers.
- `endsWithAny`: use `find.any((e) => e.isNotEmpty && endsWith(e))`, or document and assert single-grapheme entries.

---

## Missing Tests

Emoji first character, combining mark first cluster, emoji before the delimiter, multi-character suffix.

---

## Changes Made

- `capitalize`, `upperCaseFirstChar`, `lowerCaseFirstChar`, `titleCase` and `JsonTypeUtils` word capitalization split off the first grapheme cluster.
- Cuts at `indexOf` / `lastIndexOf` offsets use code-unit `substring` (getEverything*, between helpers, removal helpers, parsing, diff, patch, search-query and Levenshtein helpers).
- Behavior change: size arguments and insert positions count graphemes (`insert`, `replaceLastNCharacters`, `trimWithEllipsis`, `collapseMultilineString`, `breakLongWords`, `chunkText`, `characterNgrams`, `excerptAround`, `safeHtmlExcerpt`).
- `endsWithAny` compares whole suffixes and skips empty entries (behavior change).
- Same session: `isPalindrome`, `commonPrefix` and `commonSuffix` compare graphemes.
- Tests: the `test/string/*_test.dart` file of each changed source, plus `test/list/list_string_extensions_test.dart`, `test/parsing/*`, `test/json/json_type_utils_test.dart`, `test/niche/niche_more_utils_test.dart`.

---

## Commits

- `6975d5b` (fix, tests, CHANGELOG)
