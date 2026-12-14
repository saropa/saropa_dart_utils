# BUG-047: scanner: `string.isContainsAnyInList` flags `list.any(set.contains)` where the receiver is a Set

**File:** `tool/scanner/assets/catalog/seeds_string.json` (rule `string.isContainsAnyInList`, line ~575)
**Severity:** 🟡 Medium
**Category:** Logic Error
**Status:** Fixed (2026-12-14). New catalog guard `receiverNotDeclaredCollection` (`tool/scanner/lib/src/match/receiver_decl.dart`, wired in `matcher.dart`, applied to both `string.isContainsAnyInList` seeds) drops the match when `$1` is a bare identifier declared in the same file as a Set/List type or collection literal, unless the same name is also declared as String. Tests in `tool/scanner/test/catalog/string_rules_test.dart`.

---

## Summary

The rule matches `$2.any(($3) => $1.contains($3))` with `receiverType: String`. The token matcher cannot see declared types, so it also matches when `$1` is a `Set<String>` (or `List<String>`). `Set.contains` is exact membership. `String.isContainsAnyInList` is a substring search. The suggested rewrite is a compile error (the extension is on `String`, not `Set`) and, if forced to compile, would change exact-word matching into substring matching.

---

## Attribution Evidence

The emitter is the scanner in this repo, not `saropa_lints`.

```bash
grep -rn "string.isContainsAnyInList" tool/scanner/assets/catalog/seeds_string.json
# 575:      "id": "string.isContainsAnyInList",
# 589:      "id": "string.isContainsAnyInList",   (case-insensitive variant)
```

The Problems-panel entry reads `owner: saropa_scan`, `code: string.isContainsAnyInList`.

---

## Reproducer

```dart
const Set<String> doctorWords = <String>{'doctor', 'surgeon'};

bool hasDoctorWord(String title) {
  return title
      .split(RegExp(r'[^a-z]+'))
      .any((String word) => doctorWords.contains(word)); // LINT (wrong): receiver is a Set, exact membership
}

bool ok(String s, List<String> l) => l.any((String e) => s.contains(e)); // OK: String receiver, real match
```

Reported message: `Consider string.isContainsAnyInList(list)`, with the replacement `doctorWords.isContainsAnyInList(title.split(...))`.

Real call site: `lib/views/relationship/people_map_list_offers.dart` in the contacts app (function `peopleMapLooksLikeDoctorTitle`, before the call site was rewritten to `Set.intersection`).

---

## Expected vs Actual

| | Behavior |
|---|---|
| **Expected** | No finding when `$1` is a `Set` or `List`. The rule applies only when `$1` is a `String`. |
| **Actual** | Finding at confidence 0.8, safety `review`, with a replacement that does not compile. |

---

## Root Cause

`matcher: tokens` is textual. `receiverType: String` is only enforced by `scan --resolve`. Without it the pattern `$2.any(($3) => $1.contains($3))` cannot tell `String.contains` (substring) from `Set.contains` / `List.contains` (membership). `precision_regression_test.dart:85` already documents this ambiguity for the List form and treats it as acceptable because `--resolve` downgrades it. The editor integration does not run `--resolve`, so the unresolved finding reaches the user.

---

## Impact

- Editor users see a wrong suggestion on every `list.any(set.contains)` and `list.any(list.contains)` site.
- Applying the rewrite is a compile error. A reviewer who forces it with a String receiver changes exact-word matching into substring matching (for example `doctoral` would match `doctor`).

---

## Suggested Fix

- In the editor path, drop findings whose `receiverType` cannot be confirmed, or lower them to a hint, when the receiver is not provably a `String`.
- Or skip the rule when `$1` is a bare identifier whose declaration is a `Set`/`List` literal or type in the same file.

---

## Expected Results (test both)

Must still be reported:

```dart
bool a(String s, List<String> l) => l.any((String e) => s.contains(e));
```

Must not be reported:

```dart
const Set<String> words = <String>{'a'};
bool b(List<String> parts) => parts.any((String w) => words.contains(w));
```

---

## Missing Tests

`test/catalog/string_rules_test.dart` has only the String-receiver positive case and a `e.contains(s)` negative case. Add the Set-receiver negative above.

---

## Environment

- saropa_dart_utils scanner: current `main`
- Triggering input: contacts app, `people_map_list_offers.dart`
- Workaround in the consumer: rewritten to `peopleMapDoctorTitleWords.intersection(words.toSet()).isNotEmpty`. The documented suppression is `// saropa_scan:ignore string.isContainsAnyInList` on the same or previous line.

---

## Finish Report (2026-12-14)

Defect: the token matcher cannot see declared types, so `string.isContainsAnyInList` fired on `list.any(set.contains)` where the receiver is a `Set` or `List`. The suggested rewrite did not compile and would have turned exact membership into substring search.

Changes:
- `tool/scanner/lib/src/match/receiver_decl.dart`: `isDeclaredCollection(source, name)` reports whether a bare identifier is declared as Set/List/Iterable (typed declaration or literal initialiser with a declaration keyword) anywhere in the same file. Balanced-bracket scan handles record and nested generics. A same-name String, dynamic, var/final/const/late with non-literal initialiser, or untyped closure parameter cancels the veto, so real findings are kept.
- `matcher.dart`: token-rule loop skips the match when the guard `receiverNotDeclaredCollection` is set and the receiver is a declared collection. `guards.dart` documents the key as enforced in the matcher.
- `seeds_string.json`: guard added to both rule variants; embedded catalog regenerated.
- Tests in `tool/scanner/test/catalog/string_rules_test.dart`: String receiver still reported; Set, List, literal-initialised, record-generic and nested-generic receivers not reported; same-name String in another scope and field-assignment literals do not suppress. Focused run of string_rules, precision_regression and catalog_embed tests: 272 passed, 0 failed.

Known limits: collections declared in another file and `obj.words` style receivers are still reported (`--resolve` covers them). A collection inside a record type nested in another generic over-vetoes.

Follow-up (comment/string blanking):
- Commit 8d5db74: `blankCommentsAndStrings` in `tool/scanner/lib/src/match/lexer.dart` lexes the file once and blanks comments and string-literal text (interpolation code kept) before the declaration regexes run, so `// Set<String> w;` or `'Set<String> w'` no longer fakes a declaration. `receiver_decl.dart` caches the blanked source by identity; the matcher passes one string instance per file, so the single-entry cache needs no explicit clear.
- Review follow-up commit (see git log, subject "Scanner: regex fallback when lexer fails"): on lexer failure the source used to be returned unchanged, silently re-enabling decoys. `blankCommentsAndStringsFallback` (regex: `//`, `/* */`, plain/raw/triple-quoted strings) now runs instead. The front-end scanner exposes no specific failure type and could not be made to fail on 9 probed inputs (including non-ASCII identifiers), so the catch stays broad and the fallback is tested directly. New tests: interpolation keeps code, decoy in an interpolated string, string-only decoy guard, and fallback decoy/real-receiver cases.
- Focused run after the follow-up (string_rules, precision_regression, catalog_embed): 311 passed, 0 failed.

Commits: 8bb7ec0, 53c62bf, 323341c, 8d5db74, plus the follow-up commit above.
