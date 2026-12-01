# Writing a catalog rule

Rules are JSON entries in `assets/catalog/*.json` (hand-written: `seeds.json`; generated: `generated.json`, never edit by hand, regenerate with `saropa_scan catalog --refresh`). Projects can add their own directories via `catalog:` in `saropa_scan.yaml`.

File shape: `{"version": 1, "entries": [ ... ]}`. Several entries may share an `id` (one per code shape).

## Entry fields

| Field | Meaning |
|---|---|
| `id` | `area.name`, used in config, suppression, baselines |
| `util` | the saropa member that replaces the code |
| `import` | `package:saropa_dart_utils/...` file to import on fix |
| `matcher` | `tokens`, `regex`, or `reference` (docs only, never matched) |
| `pattern` | see below; empty for `reference` |
| `replacement` | replacement text with the same holes; omit for report-only rules |
| `receiverType` | expected type of `$1`, e.g. `String` |
| `confidence` | 0-1 likelihood the match is a true duplicate |
| `safety` | `safe`, `review`, `unsafe` |
| `message`, `notes` | user-facing text; caveats |

## Template syntax (`tokens`)

`pattern` is Dart source. Matching ignores spacing, comments, and local names. Holes: `$1`..`$9` match operand expressions (the same hole repeated must match the same expression); `$A`..`$F` match argument holes. Example:

```json
{"id": "string.capitalize", "matcher": "tokens",
 "pattern": "$1[0].toUpperCase() + $1.substring(1)",
 "replacement": "$1.capitalize()", "receiverType": "String",
 "confidence": 0.9, "safety": "review",
 "import": "package:saropa_dart_utils/string/string_case_extensions.dart",
 "message": "Consider string.capitalize() ..."}
```

For `regex`, `pattern` is a Dart RegExp source; use only when the token form cannot express it.

## Safety tiers

- `safe`: behaviour-identical for all inputs of `receiverType`; applied by default `fix`.
- `review`: equivalent in normal use but differs on edge cases (empty string, null, exceptions); applied only with `--safety review`.
- `unsafe`: report only, never auto-applied.

When in doubt choose the lower tier and state the difference in `notes`. Confidence below ~0.6 should be report-only (omit `replacement`).

## Tests and verification

1. Add a fixture under `tool/scanner/test/fixtures/` with positive and near-miss negative cases.
2. Add/extend a test in `tool/scanner/test/catalog_match_test.dart` asserting matches, non-matches, and the replacement text.
3. Run `dart test` in `tool/scanner`.
4. Dry run against a real project: `saropa_scan fix <project> --dry-run --rule <id>`; read every hunk, then analyze/test the result.
5. Check the replacement semantics against the util's implementation in `lib/`; document differences in `notes`.
6. After library changes, `saropa_scan catalog --refresh` and review the generated diff.
