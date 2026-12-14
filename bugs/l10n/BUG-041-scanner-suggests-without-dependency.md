# BUG-041: scanner: suggestions and fixes in packages that do not depend on saropa_dart_utils

**File:** `tool/scanner/lib/src/pipeline.dart`
**Severity:** 🟡 Medium
**Category:** Logic Error
**Status:** Open

---

## Summary

A finding is emitted with a replacement even when the package that owns the file has no `saropa_dart_utils` dependency. Nested packages inside a consumer app (vendored forks, local packages) and archived `*.old` files received suggestions that cannot compile. About 40 wrong findings had this as a cause (30 of them `num.isBetween`).

## Reproducer

Any matching line in a package without the dependency, for example `List<int> k(List<int>? l) => l ?? [];` gives `list.orEmpty`. Only the run footer says `not a dependency of this project`, and the VS Code Problems export carries no such note.

## Suggested Fix

Resolve the dependency per file from the nearest `pubspec.yaml`, not only the scan root. For a nested package without it, drop the finding. For a root project without it, keep the finding but emit no fix and say `not installed` in the message. Skip `*.old` files.

## Expected Results (test both)

Must still be reported:

```dart
// in a package whose pubspec lists saropa_dart_utils
List<int> k(List<int>? l) => l ?? [];
```

Must not be reported (or must not carry an automatic fix, where stated):

```dart
// same line in <root>/packages/no_dep/lib/x.dart (nested pubspec without the dependency)
// same line in <root>/.dev/code/x.dart.old
```

## Local Examples (files on disk)

- `annotateUtilVersion` sets `notInstalled`: [pipeline.dart](../tool/scanner/lib/src/pipeline.dart) line 230
- Footer text: [cli.dart](../tool/scanner/lib/src/cli.dart) line 978
- Problems message: [publish.ts](../extension/src/diagnostics/publish.ts) line 23

## Evidence

Reproduced on 2026-12-04 with the current checkout (pubspec 2.2.1 plus unreleased scanner changes): `dart run bin/saropa_scan.dart scan <scratch project>` from `tool/scanner`. The scratch project has no dependency on `saropa_dart_utils` and no `package_config.json`. All reproducer findings were emitted with only the footer note. Counts come from a source-reading review of one 1,782-finding scan of a consumer app. Nothing there was compiled. Nested-package behavior was read from source, not scanned here.
