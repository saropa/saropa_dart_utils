# 04 Storage and data model for `.saropa_scan/`

Scope: per-project state of saropa_scan (CLI + VS Code extension + optional daemon). Context: ARCHITECTURE.md (cache
under `.saropa_scan/cache/`, `history/`), dupes/06 (content-hash `.blk` shards, `clusters.db` JSONL, baseline).

## 1. Options compared
| Option | Pros | Cons | Verdict |
|---|---|---|---|
| Flat JSON per file / NDJSON shards | zero deps, diffable, trivial recovery (drop one shard), cross-OS, any tool can read | no queries, whole-shard rewrite, parse cost (~4 us/block JSON) | Good for small human-facing state |
| Content-addressed object store (git-like, `objects/ab/cdef..`) | free dedup of vendored copies/renames, per-object atomic write, no locking for readers, GC by mark-sweep | many tiny files (5k files -> 5k objs; FS overhead on Windows/AV), needs an index for "which object for path" | **Best for per-file facts** (matches 06's content-hash shards) |
| SQLite (sqlite3 FFI / drift) | queries, transactions, WAL multi-reader/1 writer, crash-safe | native lib: Linux/macOS ship it, **Windows does not** -> must bundle `sqlite3.dll` (package `sqlite3` >=2.x uses build hooks to ship it; pure `dart run`/`dart pub global activate` path works but adds ~1 MB + first-run hook), drift needs codegen + Flutter-ish deps; binary blob not git-diffable; VS Code ext (Node) cannot read it w/o second driver | Optional, not core |
| LMDB / mmap'd binary | fastest reads | Dart has no portable mmap, FFI + native build per OS, map-size tuning, Windows file-lock quirks | Reject |
| Append-only log + compaction | cheap writes, crash-safe by construction (torn tail ignored), git-merge friendly for decisions | needs compaction, replay on load | **Best for Decisions, RunHistory, Undo journal** |

Micro-benchmark (this sandbox, Dart 3.9.4, raw FFI to system libsqlite3.so.0, 5,000 files x 8 blocks x 40 fps = 40k rows; package `sqlite3`/`drift` not
fetched, FFI direct instead; Linux tmpfs-ish disk, so absolute numbers are optimistic):
- JSON 1 shard/file: write all 414 ms; **read+decode all 160 ms**; rewrite 1000 shards 80 ms (non-atomic) / **316 ms with tmp+rename**.
- NDJSON single file: write 779 ms; read+decode all 178 ms; 17.6 MB.
- SQLite: open 8.7 ms; insert 40k rows one txn 478 ms; full scan 24 ms; 1000 point lookups 5 ms; **1000 autocommit updates 5.5 s** (no index; shows txn-batching is mandatory); db 20 MB.
- Dart cold start of an empty `dart run` is 0.24 s, so storage open cost (<10 ms either way) is noise. Reads are not the problem for either; SQLite wins only on ad-hoc queries
  and in-place small updates; JSON/blobs win on dependencies, diffability, and per-shard crash isolation. Native-lib availability is the deciding factor.

## 2. Recommendation (hybrid, no mandatory native dependency)
1. **Per-file facts**: content-addressed binary objects (06's `.blk` format) + a small path index. Immutable, written tmp+rename, never locked.
2. **Findings / cluster index / run summaries**: JSON (pretty, sorted keys) for committed artifacts; NDJSON for bulk.
3. **Decisions, run history, undo journal**: append-only NDJSON with periodic compaction (sorted by key so git merges cleanly).
4. **SQLite = optional derived query cache** (`--db`/daemon only): rebuilt from 1-3, never the source of truth, so corruption = delete it.
   Revisit if the daemon needs live queries ("all findings for file X across rules") faster than ~50 ms on 100k-finding repos.

## 3. Entities, lifetimes, ER diagram
```
 Config(saropa_scan.yaml)--hash--+            +--- Catalog(version,hash)
                                 v            v
 SourceFile --1:1--> FileFacts[objectId=contentHash+extractorVer] --1:N--> BlockFacts --N:M--> Cluster
     |                    | (hash, tokDigest, metrics, deadRefs)               (stable shapeId/occId)
     |                    +--1:N--> Finding[ruleId, range, msgArgs, fingerprint] --0..1--> Decision
     |                                                                              (accept|reject|snooze, scope)
 Run[runId] --N--> Finding snapshot (by ref)   Run --1--> Provenance manifest (inputs, tool/catalog/cfg hash, git sha)
 Run --0..N--> UndoJournal(fix batch)  --N--> FileEdit(path, preHash, postHash, patch)
```
| Entity | Lifetime | Where | Git? |
|---|---|---|---|
| FileFacts/BlockFacts | until contentHash unreferenced (GC) | `objects/` | ignore |
| Findings (per file) | = FileFacts + rule/catalog version | cache `findings/<objId>.json` | ignore |
| Cluster (stable IDs) | persistent across runs (06 sec.6: shapeId+occurrence anchors) | `state/clusters.jsonl` | **commit** (small) |
| Decisions | persistent, human intent | `decisions.jsonl` (team) + `local/decisions.jsonl` (me) | team: commit; local: ignore |
| Baseline | persistent, regenerated deliberately | `baseline.json` | **commit** |
| RunHistory/trends | rolling, N=50 / 90 d | `history/runs.jsonl` + `history/<runId>.json` | ignore (optionally export trend CSV) |
| Provenance manifest | per run; kept with run + reports | `runs/<id>/manifest.json` | ignore; embed digest in SARIF `properties` |
| Undo journal | until applied-fix retention (14 d / 20 batches) | `undo/<batchId>.json` | ignore |
| Caches | until key mismatch/GC | `cache/` | ignore |

## 4. Directory layout
```
.saropa_scan/
  .gitignore            # self-managed: "*" then "!.gitignore !baseline.json !decisions.jsonl !state/ !state/clusters.jsonl"
  VERSION               # {"layout":3,"tool":"0.9.1"}   (tiny; read first, before anything else)
  baseline.json         # COMMITTED  sorted, pretty, stable keys, no timestamps in body
  decisions.jsonl       # COMMITTED  append-only team decisions
  state/clusters.jsonl  # COMMITTED  stable cluster identity (06 sec.6)
  local/decisions.jsonl # ignored    personal snoozes/rejects (overlay on team decisions)
  objects/ab/cdef12...  # ignored    content-addressed FileFacts (key=xxh3-128(bytes)+extractorVer)
  index/paths.ndjson    # ignored    posix-relpath -> objectId, size, mtime (mtime = pre-filter only)
  cache/<toolH>-<catH>-<cfgH>/  findings, per-rule results (whole dir dropped on key change)
  history/runs.jsonl  history/<runId>.json
  runs/<runId>/manifest.json  last -> symlink-free pointer file `last_run.json`
  undo/<batchId>.json
  lock/writer.lock  lock/daemon.json     run.log (rotating, 1 MB x 3)
  tmp/                  # same volume as everything else => rename is atomic
```
Guidance: tool writes `.saropa_scan/.gitignore` itself (inverted allowlist above), so users need not edit root `.gitignore`; `init` also prints the one-line
root suggestion `.saropa_scan/` only for teams that choose to commit nothing. Everything outside the committed set is deletable at any time with no loss
of intent (only speed).

## 5. File formats (examples)
`decisions.jsonl` (one JSON per line, last-write-wins per `key`, tombstone = `"status":"open"`):
```json
{"v":1,"key":"f:avoid_dup_parse|lib/a.dart|9f3c2a71e0b4","status":"accept","reason":"legacy","by":"dave","at":"2026-11-30T10:02:11Z","expires":null}
{"v":1,"key":"c:shape_k2m4q7x1","status":"snooze","until":"2027-02-01","by":"ci"}
```
Finding keys are **fingerprints, not line numbers**: hash(ruleId, enclosing-symbol path, normalised-token digest of the flagged node, nth-occurrence). Survives
reformat, line shifts, file moves (symbol path falls back to content hash). Cluster keys: `shapeId` (medoid structHash) + `occ` list of block anchor keys.
`baseline.json`: `{"layout":3,"toolMajor":0,"catalogHash":"..","entries":[{"key":..,"rule":..,"path":"lib/a.dart"}]}` sorted by key (minimal diffs).
`objects/..` FileFacts binary (little-endian): magic `SSF1`, u16 schemaVer, u16 extractorVer, u64 fileHash, u32 tokDigest, then block table (48 B header + delta-varint fp
array per 06 sec.1), metrics section (LOC, cyclomatic, cognitive, nesting, per-fn), deadRefs (declared symbol ids + referenced ids, as 64-bit name hashes), TLV trailer with
unknown-tag skipping + CRC32. **No source text, no identifiers in clear unless a Finding message needs them (stored in finding record as msg args, re-derivable).**
`history/runs.jsonl`: `{"runId":"r_20261201T0912Z","git":"a1b2c3d","tool":"0.9.1","cat":"9c..","cfg":"41..","files":812,"cached":790,"findings":{"new":3,"total":412},"ms":2310,"complete":true}`
`manifest.json`: inputs (git sha, dirty flag, file-set digest), tool/catalog/config hashes, flags, platform, host-independent timings; reproducibility = same manifest => same findings.
`undo/<id>.json`: `{"batch":"u_..","rule":"..","edits":[{"path":"lib/a.dart","preHash":"..","postHash":"..","patch":"<unified diff>","eol":"lf"}]}`; undo refuses if current hash != postHash.

## 6. Versioning, compat, migrations
- Three independent versions: `layout` (dir/file shapes), per-object `schemaVer`, and cache key (tool+catalog+config hash). Cache/objects: **never migrate, just invalidate** (key mismatch = new dir; old swept by GC).
- Committed files (baseline, decisions, clusters) are the only ones needing migrations: each record has `v`; reader accepts `v <= known` and migrates in memory; writer upgrades on next write.
  Forward compat: unknown fields preserved on rewrite (round-trip via `Map`), unknown `v` > known => read-only mode with message "upgrade saropa_scan" (never overwrite).
  Backward: layout bumps only on major; a newer tool leaves `VERSION.min_reader` so older tools refuse instead of corrupting.
- Migration steps are pure functions `vN -> vN+1`, tested with golden fixtures kept in `tool/scanner/test/fixtures/storage/v1..vN`; backup `*.bak.vN` before first rewrite.

## 7. Corruption recovery
- Every write: tmp file in `.saropa_scan/tmp/` -> fsync -> `rename` (atomic on POSIX; on Windows use `MoveFileEx(REPLACE_EXISTING)` which Dart `File.rename` does; retry 3x with 50 ms backoff for AV/indexer locks).
- Objects carry CRC32; bad object => treated as miss, re-extracted, logged. Torn last line in NDJSON => ignored on read, truncated on next append. Bad committed file => refuse to overwrite; offer `saropa_scan doctor --repair` (restore `.bak`, or rebuild clusters from baseline).
- `doctor` verifies VERSION, samples N objects, checks lock staleness; `saropa_scan cache clear` is always safe.

## 8. Multi-process safety (CLI + extension + daemon)
- **Single writer per project**: `lock/writer.lock` via exclusive create (`File.open(mode: write)` + `FileLock.exclusive` try-lock; OS releases on crash) holding `{pid,host,startedAt,purpose}`. Stale = lock acquirable.
  Readers never lock: objects are immutable, index/baseline swapped atomically => snapshot-consistent readers.
- Daemon owns writes when running (`lock/daemon.json` has port/pipe); CLI/extension send requests to it, else take the writer lock themselves; a second writer waits (progress event "waiting for scan by pid N") or `--no-lock` read-only.
- Append-only logs: open with `FileMode.append`, one `write` per record < 4 KB (atomic-ish append on local FS); compaction takes the writer lock. Network/WSL-cross-mount FS: lock best-effort, warn.
- Concurrent git operations: facts are keyed by content hash, so branch switches only change the path index, never invalidate objects.

## 9. Size bounds / GC / retention
- Budgets (defaults, in config): objects 500 MB, history 50 runs/90 d, undo 20 batches/14 d, log 3 MB. 06 estimates ~12 MB per 1M LOC (150 MB at 10M) so default fits.
- GC at end of a complete run (cheap mark phase from `index/paths.ndjson`): drop unreferenced objects older than 7 d (grace for branch-switching), LRU by last-use stamp (touch via sidecar index, not atime), delete stale cache key dirs.
- Compaction of `decisions.jsonl`/`history`: rewrite when dead-lines > 50% or > 1 MB; sorted by key to keep git diffs small.

## 10. Portability and privacy
- Paths stored as POSIX-relative to the project root (`/` separators, no `..`, NFC-normalised; case preserved, collisions on case-insensitive FS detected at index time). Absolute paths only in `manifest.json` under `local` (never committed).
- Hash **normalised content** (CRLF->LF, strip BOM) so Windows/Linux checkouts with autocrlf share keys and committed baselines match across OS; `eol` recorded separately in undo journals so fixes preserve the file's line endings.
- Timestamps UTC ISO-8601; numbers are ints (no float drift); JSON keys sorted, `\n` newlines, UTF-8 no BOM; no machine-specific data in committed files.
- Privacy: store hashes, ranges, token-class histograms; no source snippets in cache. Messages/snippets only in transient reports. Undo patches DO contain code => `undo/` local-only, never committed or uploaded. Telemetry none; `--redact` hashes path segments in exported reports.

## 11. Benchmarks to run before locking this in
1. Cold/warm scan on 1k/10k/50k files: objects layout (256-way fan-out vs 4096-way) on ext4, NTFS (Defender on/off), APFS; target warm no-change scan < 1 s per 10k files (stat + index only).
2. tmp+rename cost per object on NTFS vs batching into 64-object pack files (our rename measurement: 4x slower than plain write on Linux).
3. SQLite (package `sqlite3` + bundled lib) vs NDJSON for: 100k findings load, "findings for file X" x1000, single-row update in txn; plus first-run build-hook time and `dart pub global activate` size on Windows.
4. Decisions file merge behaviour: 2 branches appending 100 lines each; compaction determinism (byte-identical output).
5. Crash injection: kill -9 during write at random points x1000; assert reader sees old or new, never partial.
6. Writer contention: 3 processes (CLI, extension-spawned CLI, daemon) hammering; verify no lost decisions and lock handoff < 100 ms.
7. Memory: peak RSS loading all block headers at 10M LOC (06 target < 300 MB), parse-time of binary vs JSON headers.
