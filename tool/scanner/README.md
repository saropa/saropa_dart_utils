# saropa_scan

Finds code that duplicates `saropa_dart_utils`, proposes fixes, and reports repeated code.
Contract: `plans/scanner/ARCHITECTURE.md`.

```
dart pub get
dart run saropa_scan scan [path] [--format text|json|jsonl|sarif|md|html] [--min-confidence 0.8]
                         [--changed-since <git-ref>] [--baseline f] [--write-baseline f] [--fail-on info|warning|none]
dart run saropa_scan fix [path] [--safety safe|review] [--dry-run] [--rule id] [--undo [--run-id id]]
dart run saropa_scan dupes [path] [--min-statements 6] [--min-occurrences 3] [--similarity 0.85]
dart run saropa_scan catalog [--refresh] [--list]
dart run saropa_scan init
```

Exit codes: 0 clean, 1 findings at/above `--fail-on`, 2 tool error.
Suppress with `// saropa_scan:ignore <ruleId>` (same or previous line) or `// saropa_scan:ignore-file <ruleId>`.
Every run writes `.saropa_scan/last_run.json`, `run.log`, `history/<ts>.json` (add `.saropa_scan/` to .gitignore).
`--format json` emits `{version, tool, root, summary, findings:[Finding...]}`; `jsonl` emits one Finding per line.
