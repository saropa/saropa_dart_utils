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

## Hardening

- Line endings and BOM: `version_changelog.py` gained `read_changelog` (returns text and a had-BOM flag) and `write_changelog`, both using `newline=""` and UTF-8. Every CHANGELOG reader and writer now goes through them (`has_unreleased_section`, `update_changelog_unreleased`, `strip_unreleased_suffix`, `update_log_link`, `retarget_old_major_links`, `get_latest_changelog_version`, `validate_changelog_version`, `has_release_intro`, `display_changelog`). CRLF, LF and the final-newline state are preserved. A leading UTF-8 BOM is split off on read so a first-line header matches `^`, and restored on write. `display_changelog` uses `splitlines` so no stray `\r` is printed.
- Ordering case: when `## [X] - Unreleased` (X = current version) and a bare `## [Unreleased]` both exist, `release_flow._resolve_unreleased` now strips the placeholder from `[X]` before the auto-bump. The bump seals X as an older release, and the later strip targets only the bumped version, so X would otherwise keep a placeholder on a header that is no longer in flight. The bumped version gets its dated header from the existing rename.
- Tests (added to `scripts/tests/test_version_changelog_suffix.py`): CRLF preserved by `update_changelog_unreleased`, `update_log_link` and `retarget_old_major_links`; LF without a final newline preserved; readers tolerate CRLF; BOM header stripped and BOM kept once on write; no BOM added when absent; ordering case at helper level and through `_resolve_unreleased` (version sync and manifest mocked, temp files only). `test_version_changelog.py` now writes its fixtures with LF explicitly, since the helpers no longer normalize line endings.
- Unverified: full publish flow end to end was not run.
