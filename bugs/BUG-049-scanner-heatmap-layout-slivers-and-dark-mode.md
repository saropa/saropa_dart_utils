# BUG-049: heatmap layout produces slivers and unlabeled leaves; dark mode themes only the body

**File:** `tool/scanner/lib/src/wow/heatmap.dart`
**Severity:** 🟡 Medium
**Category:** UX
**Status:** Open

---

## Summary

Measured on the generated HTML for the whole repo (1327 leaves). The page was never viewed in a browser (the Chrome extension was unavailable), so the rendering effects below are inferred from the markup only.

- 851 of 1327 leaves carry no label.
- 66 leaves are under 0.3% of their parent's area.
- Small top-level folders render as slivers and are effectively invisible.
- `@media(prefers-color-scheme:dark)` styles only `body`; the map border, node borders and label colors keep light-theme values.

## Cause

Slice-and-dice (alternating direction, area proportional to LOC) gives long thin rectangles when sibling sizes are skewed. A squarified layout avoids this.

## Expected Results

- Leaves below a size threshold are grouped or merged into an "other" node, or the layout is squarified.
- Folder nodes are labeled; tiny leaves expose their name via tooltip.
- Dark mode themes the map border, node borders and labels.
- The layout is checked in a real browser before the bug is closed.
