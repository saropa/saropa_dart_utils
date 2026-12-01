# Wiring the governor (for the owners of cli.dart, scan.dart, runner_api.dart, doctor)

Import: `import 'governor/governor.dart';` (pure Dart: dart:io, args, path; no new dependencies).
Nothing below is applied yet. The API never throws on governor problems (unwritable lock dir,
missing renice, no /proc): it degrades and reports a note.

## 1. cli.dart

Flags. In `addCommonFlags`, keep `--jobs` but change its help to `auto|N (default auto)` and add:

    GovernorOptions.addFlags(parser);   // --lock --lock-timeout --max-concurrent-scans --priority
                                        // --no-priority-change --max-cpu --max-memory
                                        // --min-free-memory --defer-if-busy

In `CommonOptions.from`, replace the int parse by `jobs = parseJobs(res['jobs'] as String?)`
(null means auto; a number is fixed and disables adaptive changes). Add a field
`GovernorOptions governor = GovernorOptions.fromArgs(res)` (throws FormatException: map to exit 2 as `--jobs` does).

Per command (`scan`, `dupes`, `fix`; not `doctor`, `explain`, ...), around the run:

    final gov = Governor(options: common.governor);
    final session = await gov.session(root, command: 'scan', err: e, progress: progress,
        fingerprint: <sha1 of the args that change the result: paths, rules, confidence; NOT format/progress/jobs>);
    final acq = await session.acquire();          // lock + machine slot + low priority + --defer-if-busy
    if (acq.attached) {                           // --lock attach: the other scan finished
      // Fast path: stream acq.lastRunPath (a complete .saropa_scan/last_run.json) for --format json.
      // Otherwise just fall through to a normal scan: the cache is warm, so it is nearly free:
      //   final again = await session.acquire();
    } else if (!acq.mayScan) {
      e.writeln('saropa_scan: ${acq.message}');
      return acq.exitCode;                        // 75 (EX_TEMPFAIL)
    }
    try { ...existing scan using session... } finally { session.release(); }

Rules: call `release()` in `finally` and before any `exit()`; a SIGINT/SIGTERM handler must cancel the
token and let that finally run (a killed process is still recovered via stale detection, within the
heartbeat window or immediately by dead pid). Add `75` to the exit-code table in `_usage` and the docs:
"75 another scan holds the project lock / no machine slot (retry later)". Defaults for CLI:
`--lock wait` with 60 s, then 75. For CI/non-interactive use nothing is special: the wait is always bounded.
The extension should pass `--lock fail` for scan-on-save (treat 75 as "already running, skip") and
`--lock attach` for explicit user scans, plus `--progress jsonl`.

`--no-log`: the session removes `.saropa_scan/` on release if it created it and left it empty.

## 2. scan.dart (`runScanAsync`, `_runPool`)

Add `GovernorSession? governor` to `ScanOptions`. Replace `final jobs = o.jobs ?? defaultJobs();` by

    final gov = o.governor;
    final jobs = gov?.plan.maxJobs ?? o.jobs ?? defaultJobs();   // pool CEILING; with --jobs N it is N

Keep `batchSize` computed from `jobs`. Sequential path (`n < parallelMinFiles || jobs <= 1`), after each batch:

    final adv = gov == null ? null : await gov.onBatch(BatchStats(elapsed: sw.elapsed, done: done, total: n));
    if (adv != null) { if (adv.stop) break; if (adv.sleepMs > 0) await Future<void>.delayed(Duration(milliseconds: adv.sleepMs)); }

Pool path: spawn `jobs` workers as today, then `await gov?.workersSpawned();` (lowers the new threads' priority).
Gate who runs with `WorkerGate`:

    final gate = gov == null ? null : WorkerGate(gov);
    void feed(int i) { if (cancelled || next >= batches.length) return;
      if (gate != null && !gate.admit(i)) return;            // parked until the limit allows it
      startedAt[i] = Stopwatch()..start(); ports[i].send([b, batches[b]]); }
    // when worker i returns a batch result:
    onBatch(...);
    final adv = await gov?.onBatch(BatchStats(elapsed: startedAt[i].elapsed, done: done, total: n, busyWorkers: gate?.busy));
    if (adv != null && adv.stop) { incomplete = true; finish(); return; }
    if (adv != null && adv.sleepMs > 0) await Future<void>.delayed(Duration(milliseconds: adv.sleepMs));
    final wake = gate?.done() ?? const <int>[];             // parked workers that now fit
    feed(i); for (final w in wake) feed(w);

(`gate.admit` counts the worker as busy; `gate.done()` frees the finishing worker first, so call it
once per finished batch.) `adv.batchFactor < 1` is advisory: if cheap, split the next batch in halves.
When the budget stopped the scan (`gov.incomplete`), mark the result incomplete (see 3).

## 3. Output (additive)

- jsonl progress: nothing to change. The session emits `{"event":"lock","state":...}` and
  `{"event":"throttle","reason":...,"jobs":n,"sleepMs":m}` (via `extension GovernorProgressEvents on ProgressReporter`)
  when `progress` is passed to `session()`. Consumers must ignore unknown events (protocol is additive).
  lock states: waiting, attached-waiting, acquired, recovered, attached, busy, slot-waiting, slot-acquired, unavailable.
- `progress.done({... , 'governor': session.summary()})` and add the same map as `"governor"` in last_run.json
  and the json format: `{throttled, incomplete, reasons[], jobs}`.
- Text footer: for each of `session.footerLines()` print `note: <line>` (e.g. "throttled because saropa_lints
  analysis is running (...)", "results may be incomplete (memory budget)").
- Non-jsonl modes: lock waiting messages go to `err` by the session itself:
  `another scan is running (pid N, started T); waiting…`.

## 4. runner_api.dart / dupes_command.dart / pipeline.dart

Add `final GovernorSession? governor;` to `RunContext` (set from cli.dart); `RunContext.jobs` doc becomes
"null = auto". Heavy loops in dupes/pipeline: call `await context.governor?.onBatch(...)` per unit of work
and honour `jobs`, `sleepMs`, `stop` the same way as above.

## 5. doctor (diag_doctor.dart)

    final g = await Governor().describe(root);   // JSON-safe map
Render as a "resource governance" check: project lock holder, machine slots (held/max), load/free memory,
detected analyzers + CPU, chosen plan and its `reasons`. `warn` when `analyzers.busy` or `plan.reasons` is non-empty.

## 6. Defaults at a glance

lock wait/60 s (attach 120 s, fail 0); machine slots 1; priority low (nice 10, ionice best-effort 7;
`idle` = nice 19 + ionice idle); jobs auto = start min(2, cores/2), ceiling min(cores-1, 8); free-memory floor 512 MB;
analyzer busy = combined > 50% of one core; heartbeat 3 s, stale after 30 s. Env fallbacks:
SAROPA_SCAN_LOCK, SAROPA_SCAN_MAX_CONCURRENT, SAROPA_SCAN_PRIORITY, SAROPA_SCAN_CACHE_DIR (slot dir parent).
