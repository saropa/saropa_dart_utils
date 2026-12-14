# BUG-046: scanner export lacks what a small model needs to apply findings

**File:** `extension/src/diagnostics/publish.ts`, `tool/scanner/lib/src/report/report.dart`
**Severity:** 🟡 Medium
**Category:** Documentation
**Status:** Open

---

## Summary

The VS Code Problems export of a finding holds path, range, rule code, severity, source and message. The scanner JSON already has `snippet`, `fix.safety`, `fix.edits`, `fix.addImports`, `util` and `notInstalled` ([models.dart](../tool/scanner/lib/src/models.dart) `Finding`), but they do not reach the export. A small model must reopen files and guess.

## Suggested Change

1. Provide one export command (CLI and extension) that writes, per finding: flagged code (`snippet`), enclosing function name and its line range (new), replacement text and added imports, `autofixSafe` (true only when `fix.safety` is `safe` and the package depends on the library), `notInstalled`.
2. Add `helper`: local file path and line of the helper declaration, and `example`: local file path and line of its dartdoc example or test. Resolve both against the checkout or pub cache on disk. Never an online page or repository address. Reading HTML docs is slow and costly.
3. Apply mechanical rules with `saropa_scan fix` rather than a model. Candidates after BUG-040 to BUG-045 are fixed: `castOrNull`, `isEquals`, `none`, `countWhere`, `removeAll`, `removeNonNumbers`, `isBetween`, `startOfDay`, `padWithZeros`, `lerp`, `percentageOf`, `radiansToDegrees`, `getQueryParameter`, `hasQueryParameter`, `flatten`, `byNameTry`, `singleOrNull`, `lastOrNull`, `secondOrNull`, `isInRangeExclusive`, `addDays`, `addMinutes`, `addHours`, `containsIgnoreCase`. Only entries rated `safe` apply unattended.

## Expected Results

- A finding with a fix exports non-empty `snippet`, `replacement`, `helper` (an existing local path with a line).
- A finding with no fix exports `autofixSafe: false` and no `replacement`.
- No exported field holds a web address.

## Local Examples (files on disk)

- Current Problems mapping: [publish.ts](../extension/src/diagnostics/publish.ts) line 23
- Helper declaration style to point at: [num_range_extensions.dart](../lib/num/num_range_extensions.dart) lines 19-34

## Evidence

Field list checked in source and in `--format json` output from the current checkout on 2026-12-04.
