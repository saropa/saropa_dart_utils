# Architecture overview

Full contract: [plans/scanner/ARCHITECTURE.md](../../../plans/scanner/ARCHITECTURE.md). This is the short version.

Separate Dart package (`tool/scanner`) so the published library gains no dependencies; a VS Code extension (`extension/`) shells out to the CLI.

Pipeline: discover files (`discovery.dart`, config globs) -> parse with `package:analyzer` and normalize to canonical tokens (`normalize/`) -> match against catalog patterns (`match/`, `catalog/`) -> `Finding` records (`models.dart`) -> render (`report/`: text, json, jsonl, sarif, md, html). Results are cached per file (`cache.dart`).

- `fix/`: turns finding edits into a diff, writes files bottom-up, inserts imports, journals every run for undo.
- `hash/` + `clones/`: structural fingerprints and winnowing for `dupes`.
- `wow/`: additional analyses.
- `cli.dart`: command dispatch; optional commands register through `runner_wiring.dart`.

The single interchange record is `Finding`; JSON, JSONL and SARIF derive from it. Catalog entries live in `assets/catalog/*.json` (generated from the library plus hand-written seeds).
