# BUG-047: `saropa_scan heatmap <path>` scans the repo root instead of the given path

**File:** `tool/scanner/lib/src/commands/wow_heatmap.dart`
**Severity:** 🟡 Medium
**Category:** Correctness
**Status:** Open

---

## Summary

The positional path is applied to the scan (`scanProject(paths: [target])`) but not to the file list that feeds the treemap. The treemap therefore covers every Dart file under the root.

## Reproduction

```
cd tool/scanner
dart run bin/saropa_scan.dart heatmap lib --output D:\tmp\h.html
```

Observed: 1327 files, including `tool/`, `example/` and `scripts/`. Expected: only files under `lib/`.

## Suspected Location

`HeatmapCommand.run` in `wow_heatmap.dart`: `readSources(root, projectDartFiles(root, configFor(root, c), useGitignore: c.useGitignore))` ignores `target`. Findings are filtered by the path but the LOC map is not, so unscanned files appear as green (0% replaceable) leaves.

## Expected Results

- With `heatmap lib`, `files` in the output equals the number of Dart files under `lib/`.
- No leaf outside the given path appears in the HTML.
