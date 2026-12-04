# BUG-038: `isValidIpv4()` accepts hex, space and sign; `removeQuery()` / `stripFragment()` leave bare delimiters

**File:** `lib/parsing/parsing_more_utils.dart`, `lib/url/url_extensions.dart`, `lib/url/url_build_utils.dart`
**Severity:** 🟡 Medium
**Category:** Edge Case
**Status:** Closed

---

## Summary

`isValidIpv4` accepts parts that are not decimal octets. `removeQuery` and `stripFragment` empty the component instead of removing it, so `?` and `#` stay in the string.

---

## Attribution Evidence

```bash
grep -rn "isValidIpv4\|removeQuery\|stripFragment" lib/
# lib/parsing/parsing_more_utils.dart:34, lib/url/url_extensions.dart:28, lib/url/url_build_utils.dart:31
```

---

## Reproduction

```dart
isValidIpv4('0x1F.0.0.1'); // ACTUAL: true  EXPECTED: false
isValidIpv4(' 1.0.0.1');   // ACTUAL: true  EXPECTED: false
isValidIpv4('+1.0.0.-0');  // ACTUAL: true  EXPECTED: false

final Uri u = Uri.parse('https://x.com/a?q=1#top');
u.removeQuery();                      // ACTUAL: https://x.com/a?#     EXPECTED: https://x.com/a
u.removeQuery(removeFragment: false); // ACTUAL: https://x.com/a?#top  EXPECTED: https://x.com/a#top
stripFragment(Uri.parse('https://x.com/a#top')); // ACTUAL: https://x.com/a#
```

The `int.tryParse` and `Uri.replace` behavior was confirmed by running the SDK calls the methods make.

---

## Root Cause

- `int.tryParse(p)` accepts `0x` prefixes, surrounding whitespace and a leading sign.
- `Uri.replace(query: '', fragment: '')` keeps an empty component, which prints its delimiter. `joinUrl` in `url_build_utils.dart` uses the same `replace(fragment: '')`.

---

## Suggested Fix

- Require each part to match `^[0-9]{1,3}$` before parsing.
- Use `uri.removeFragment()` for fragments. To drop the query, rebuild the `Uri` without a `query` argument.

---

## Missing Tests

The inputs above, asserting on `toString()`.

---

## Changes Made

- `isValidIpv4` requires each part to match `^[0-9]{1,3}$`; `parsePortFromHostPort` accepts ASCII digits only.
- `removeQuery` rebuilds the URI without the query (and fragment by default); `stripFragment` and `buildUri` use `removeFragment()`; `addQueryParameter` and `uriWithQueryParams` drop an empty query.
- Tests: `test/parsing/parsing_more_utils_test.dart`, `test/url/url_extensions_test.dart`, `test/url/url_build_utils_test.dart`, `test/url/path_query_untested_test.dart`.

---

## Commits

- `6975d5b` (fix, tests, CHANGELOG)
