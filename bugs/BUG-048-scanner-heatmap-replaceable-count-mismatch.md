# BUG-048: heatmap page header replaceable count (334) differs from the report summary (299)

**File:** `tool/scanner/lib/src/wow/heatmap.dart`, `tool/scanner/lib/src/commands/wow_heatmap.dart`
**Severity:** 🟢 Low
**Category:** Correctness
**Status:** Open

---

## Summary

The HTML header reads `N LOC, 334 replaceable (x%)`; the command summary reads `299 replaceable finding(s)`. Both say "replaceable" with no unit, so they read as the same quantity.

## Suspected Location

- Header: `renderHeatmapHtml` prints `root.replaceable`, the count of distinct lines covered by replaceable findings (union of line ranges per file, capped at file LOC).
- Summary: `HeatmapCommand.run` prints `scan.findings.where(w.isReplaceable).length`, a count of findings.

Different units (lines vs findings), so the numbers legitimately differ. Not confirmed as the only cause: `_build` keys its line sets by `findingFile(f)` without normalizing separators, while the lookup normalizes `\` to `/`; a backslash path would drop its lines.

## Expected Results

- The header states its unit ("334 replaceable LOC") and the command summary states "299 findings covering 334 LOC", or both use the same quantity.
