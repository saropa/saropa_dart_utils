# Changelog placeholder suffix stripping

The publish flow stripped only a literal `- Unreleased` suffix from the released version's CHANGELOG header. Other placeholder suffixes (Pending, Draft, WIP, TBD, and similar) could therefore ship in a released header.

## What changed

- `strip_unreleased_suffix` in `scripts/modules/version_changelog.py` removes any word from the single `PLACEHOLDER_WORDS` constant after `- en-dash em-dash : |`, or wrapped in `()`/`[]`, case-insensitive with flexible whitespace. Matching is anchored to the header line of the released version only.
- `scripts/modules/release_flow.py` success message made generic.
- Review fixes:
  - The file is now read and written with `newline=""`. Previously default text mode normalized CRLF to LF on read and wrote CRLF on Windows, rewriting every line ending of the file.
  - The lookahead after the placeholder word accepts only a dash or end of line (CRLF-aware). Previously `:` or `|` also qualified, so a real title such as `## [2.4.0] - Next: Plugin API` lost its `- Next`.
- Reviewed with no defect found: regex escaping of the version (`re.escape`), `2.4.1` vs `2.4.10`, `[Unreleased]` and body text untouched, no nested quantifiers (no catastrophic backtracking), idempotence, function length (<= 20 lines).

## Tests

`python -m pytest scripts/tests/test_version_changelog_suffix.py -q`: 15 passed, 187 subtests passed. Added: CRLF preserved, LF with no trailing newline preserved, colon/pipe titles untouched. No other test references `strip_unreleased_suffix`, `PLACEHOLDER_WORDS` or the old message text "stripped '- Unreleased'".

## Unverified

- Full publish flow end to end was not run.
- When both `## [X] - Unreleased` and `## [Unreleased]` exist, `_resolve_unreleased` runs first and may bump to the next version, so the `- Unreleased` suffix on `[X]` is not stripped (strip targets the bumped version). Behavior is unchanged and unaddressed.
- `update_changelog_unreleased` and other helpers still read/write in default text mode (same line-ending normalization).
- A UTF-8 BOM before a first-line header would prevent a match; not tested.
