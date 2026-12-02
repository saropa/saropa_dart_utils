# Scanner dynamic-type analyzer errors

Two analyzer errors in the scanner source: `argument_type_not_assignable` at `assure/inline.dart` (dynamic offsets passed to int parameters) and `set_element_type_not_assignable` at `report/report.dart` (dynamic cluster id inserted in a `Set<Object>`). Both are type-only; runtime behavior is unchanged.

## Finish Report (2026-12-01)

- `assure/inline.dart`: `_LocalRenamer.decls` changed from `List<dynamic>` to `List<Token>`; loop variable typed `Token`; `analyzer/dart/ast/token.dart` imported.
- `report/report.dart`: cluster id expression cast to `Object?` before the `?? f.hash` fallback.
- `extension/scanner-src/` is a gitignored copy of `tool/scanner`; it shows the errors until the extension build regenerates it.
- Verification: `dart analyze` on both files, 0 errors and 0 warnings. `dart test` on assure, inline (flat, snippets) and metrics tests: 55 passed, 1 skipped.
- Code review (low): no findings.
- Not run: the full scanner suite and e2e tests.
