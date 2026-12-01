# 15. Resource governance: be a polite citizen next to the analyzer

Status: implemented in `tool/scanner/lib/src/governor/` (not yet wired into cli.dart/scan.dart; see `WIRING.md` there). Tests: `test/governor/` (54 tests).

## Problem
The scanner runs on the same machine as the Dart analysis server and the Saropa Lints plugin/LSP, which already use a lot of CPU and memory. Several scanners (VS Code windows, CLI + extension, scan-on-save bursts) must never pile up, and one scan must never starve the editor.

## Policies and defaults (and why)
| Policy | Default | Why |
| --- | --- | --- |
| Single-flight lock per project (`.saropa_scan/scan.lock`) | `--lock wait`, 60 s, then exit 75 | A second scan of the same tree repeats work and doubles load. Waiting is friendly for humans; the bound keeps CI from hanging. `fail` = scan-on-save; `attach` = explicit user scans (reuse the finished `last_run.json`, only if the holder ran the same fingerprint). |
| Machine slots (`maxConcurrentScans`, `~/.cache/saropa_scan/slots/slot-N.lock`) | 1 across all projects | Two workspaces scanning at once is the typical pile-up. Same lease code as the project lock. |
| Priority | `low`: nice 10 + ionice best-effort 7; `idle`: nice 19 + ionice idle; macOS renice + `taskpolicy -b`; Windows `BelowNormal`/`Idle` | The editor stays responsive. Applied off the critical path; best effort; never fails a scan; never raises priority if already lower. |
| Parallelism | `--jobs auto`: start min(2, cores/2), ceiling min(cores-1, 8) | `cores-1` workers on a laptop with a busy analyzer is what hurts. Each isolate also holds the catalog in memory. |
| Scale down | other load > 0.7 x cores (own workers subtracted), PSI cpu avg10 > 50, free memory < 512 MB: 1 worker. Moderate (> 0.5 or PSI > 25): minus one | Immediate drop, slow rise: up needs 2 quiet readings (load < 0.3, PSI < 5, memory headroom 2x floor). Re-evaluated every batch, samples cached 1 s. |
| `--max-cpu P` | none | Duty cycling: worker cap floor(P% x cores), then sleep = batch time x (1/duty - 1). An approximation, not a hard limit. |
| `--max-memory MB` | none | Over budget: 1 worker, half batches. Over 125%: stop early; footer says "results may be incomplete". Uses `ProcessInfo.currentRss` (whole process, all isolates). |
| Coexistence | on | Detects `analysis_server`, `language-server`, `saropa_lints`, `lsp_server` command lines; busy when combined CPU > 50% of a core. Polite mode: 1 worker, sleep = 1x batch time, reason "throttled because saropa_lints analysis is running". `--defer-if-busy N` waits up to N s first, then proceeds at the reduced rate. Detection cached 15 s. Read only: nothing is ever killed or signalled. |

Explicit `--jobs N` is honoured as given (no adaptive changes); sleeps, memory stop and the lock still apply.

## Lock design
Exclusive create (`O_EXCL`/`CREATE_NEW`), no flock. File holds pid, start time, command, token, Linux process start tick (pid reuse), fingerprint. A heartbeat file is rewritten every 3 s by a tiny isolate, so a busy main isolate does not look dead; it also carries `{phase, done, total}` for attachers. Stale = dead pid, reused pid, heartbeat older than 30 s, or an unreadable file older than 5 s. Recovery is serialised by a `.guard` file so two recoverers cannot steal a fresh lock; release deletes only a lock carrying our token. An unwritable lock dir degrades to "proceed with a note".

## Events (additive jsonl)
`{"event":"lock","state":"waiting|attached-waiting|acquired|recovered|attached|busy|slot-waiting|slot-acquired|unavailable",...}` and `{"event":"throttle","reason":...,"jobs":n,"sleepMs":m}` (only on change). `Governor.describe(root)` gives the doctor JSON.

## Measured overhead of the governor (Linux x64, 4 cores, machine load average about 8)
- AOT executable: plan 5-8 ms (includes one `/proc` pass over about 130 processes), acquire (project lock + slot + heartbeat isolate) 1-5 ms, per-batch hook under 1 ms (2 ms first call), release under 1 ms. Total 7-14 ms warm; one outlier of 99 ms under load.
- JIT (`dart test`): median 5-8 ms warm, first run 130-310 ms (JIT warm-up). Not representative for the shipped executable.
- Priority change (renice + ionice, two spawns) costs about 100 ms JIT but runs concurrently with the scan, not before it.
- Windows PowerShell calls (priority, CIM sampling, process list) cost 0.3-1 s each; they are rate limited (sample ttl 5 s) and off the critical path where possible. Not measured.

## Honest limits
- Linux only was run here. The macOS (`sysctl vm.loadavg`, `vm_stat`, `ps`, `renice`, `taskpolicy`) and Windows (PowerShell CIM, `tasklist`, `PriorityClass`) code paths are written and their output parsers unit tested with canned text; the commands themselves were never executed. Expect to fix details on first real run.
- Linux nice is per thread: we renice every thread of the process and again when workers spawn (`workersSpawned()`, and every 2 s from `onBatch`); one fresh thread was observed at nice 0 until the next refresh.
- Linux CPU time uses CLK_TCK = 100 (true on all common systems). In containers `/proc/meminfo` and loadavg show the host, not the cgroup limit.
- The load average lags by about a minute; PSI (needs kernel 4.20+ with `psi=1`) reacts in 10 s. Without either (macOS has load only) we rely on the analyzer detector and fixed small defaults.
- `--max-cpu` is duty cycling by batch time, not a kernel cap. `--max-memory` sees the whole process RSS; one huge file can still exceed it inside a batch.
- Locks are advisory and per user: another user's scan is invisible unless the slot dir is shared. Network filesystems can break exclusive create semantics (old NFS).
- A stuck-but-alive scan (pid alive, heartbeat isolate alive) holds the lock until it ends; `--lock-timeout` bounds every waiter.
- `attach` reuses a finished scan only when its `last_run.json` is newer than the holder's start and the fingerprints match; otherwise the waiter scans itself (cheap, warm cache).
