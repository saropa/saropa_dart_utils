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
dart run saropa_scan exclude list|add <glob>|remove <glob> [--root dir] [--json] [--all]
```

## Large projects (contract v2)

Flags accepted by `scan`, `dupes` and `fix`:

| Flag | Meaning |
| --- | --- |
| `--progress jsonl\|bar\|none\|auto` | `jsonl` writes one JSON event per line to **stderr** (stdout stays the report): `start`, `progress` (`phase`, `done`, `total`, `file`, `elapsedMs`, `etaMs`, `cached`; throttled to <= 10/s, `done` and `elapsedMs` never decrease), `done` (`summary`), `error`. `auto` (default) draws a single-line bar on a TTY and prints nothing otherwise. Phases: scan = `discover, scan`; dupes = `discover, extract, clones`; fix = `discover, scan, apply`. |
| `--jobs N` / `-j N` | Worker isolates, files are batched per isolate (default: cores - 1; `1` = in-process). Output order is deterministic and identical for every N. |
| `--no-cache` | Neither read nor write `.saropa_scan/cache/` (`scan --no-log` implies it). |
| `--no-gitignore` | Do not honour `.gitignore` (root, nested and `.git/info/exclude`; negation and dir-only rules supported). Ignored directories are never walked. |
| `--exclude <glob>` | Extra exclude glob, repeatable (added to `exclude:` in saropa_scan.yaml). |
| `--exclude-from <file>` | One glob per line, `#` comments allowed. |

Cache: `.saropa_scan/cache/scan-v1-<key>.json` holds per-file findings keyed by file path + SHA-1 of the content;
`<key>` hashes the tool version, the catalog and the findings-relevant config (`severities`, `ignore`, `minConfidence`),
so changing any of them starts a fresh cache and removes the stale file. `lowPriority*` settings are applied after the
cache, so they never invalidate it. A pre-filter skips parsing files that cannot match any active rule (every token of a
rule's pattern must occur, in order, in the source; regex rules are run directly). The `dupes` command is not cached yet.

`saropa_scan exclude add|remove` edits only the `exclude:` list of `saropa_scan.yaml` (block or inline list), keeping
comments and all other lines; `exclude list --json` prints the user globs as a JSON array.

SIGINT/SIGTERM stop the run promptly: the cache is flushed, a final `{"event":"done","summary":{"cancelled":true,...}}`
is emitted, and the exit code is 130 / 143.

Exit codes: 0 clean, 1 findings at/above `--fail-on`, 2 tool error.
Suppress with `// saropa_scan:ignore <ruleId>` (same or previous line) or `// saropa_scan:ignore-file <ruleId>`.
Every run writes `.saropa_scan/last_run.json`, `run.log`, `history/<ts>.json` (add `.saropa_scan/` to .gitignore).
`--format json` emits `{version, tool, root, summary, findings:[Finding...]}`; `jsonl` emits one Finding per line.
