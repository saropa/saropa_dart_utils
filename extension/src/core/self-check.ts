/**
 * Startup self-check: can the scanner run on this machine? Asked after an install or update until the version has a settled answer
 * (pure; the vscode side injects everything, see cli/self-check-startup.ts, and self-check-memory.ts decides what is remembered).
 */
import { parseDoctor } from './doctor';
import { MAX_FAILED_ATTEMPTS, SelfCheckStore } from './self-check-memory';
import { UntrustedWorkspaceError } from './trust';
import { ScanCancelledError, ScannerBusyError } from './types';

export type SelfCheckVerdict = 'ok' | 'cannot-run' | 'inconclusive';
export interface SelfCheckResult { verdict: SelfCheckVerdict; detail: string }

export interface SelfCheckDeps {
  /** Extension version being checked. */
  version: string;
  /** Settled answers, failure count and the claim between windows. */
  store: SelfCheckStore;
  /** Why the scanner must not be run right now (untrusted, no folder, shutting down), or undefined. */
  blocker(): string | undefined;
  /**
   * The scanner discovery the extension already started; undefined when none has. Never starts one, so never prompts.
   * Must reject after a time limit: discovery can sit behind a consent dialog that is never answered.
   */
  scannerReady(): Promise<unknown> | undefined;
  /** Runs `doctor --json` and resolves with its output. */
  doctor(): Promise<string>;
  /** Runs `--version`, which reads nothing from the project, and resolves with its output. */
  versionProbe(): Promise<string>;
  /** True when this window already showed a "scanner cannot be set up" warning. */
  alreadyWarned(): boolean;
  warn(detail: string): void;
  log(line: string): void;
}

/** Cap on the failure text copied into the log: enough for a stack of `dart` errors, not a whole report. */
const MAX_DETAIL = 2000;

/**
 * Shortens text for the log only. The detail itself stays whole until it has been redacted ("Copy Diagnostics"): a cut inside
 * a home path would leave a fragment that redaction no longer recognizes.
 */
const forLog = (s: string): string => s.slice(0, MAX_DETAIL);

/**
 * A doctor report proves the scanner runs, even one listing blockers: those describe the project, and the Doctor command
 * explains them. Output that is no report means whatever was launched is not a working scanner.
 */
export function judgeReport(raw: string): SelfCheckResult {
  const report = parseDoctor(raw);
  if (!report) { return { verdict: 'cannot-run', detail: `doctor printed no report: ${raw.trim() || '(no output)'}` }; }
  const blockers = report.blockers > 0 ? `, ${report.blockers} project blocker(s) (run "Doctor" for details)` : '';
  return { verdict: 'ok', detail: `scanner ${report.scanner} runs${blockers}` };
}

/**
 * Cancel, a busy lock and missing trust say nothing about the machine; every other failure does. A scanner call that ran into its
 * time limit (TimeLimitError) is a failure too: a scanner that always hangs would otherwise never be reported.
 */
export function judgeError(e: unknown): SelfCheckResult {
  // Not shortened here: see forLog.
  const detail = e instanceof Error ? e.message : String(e);
  const unknown = e instanceof ScanCancelledError || e instanceof ScannerBusyError || e instanceof UntrustedWorkspaceError;
  return { verdict: unknown ? 'inconclusive' : 'cannot-run', detail };
}

/** What `saropa_scan --version` prints. */
export const VERSION_LINE = /^saropa_scan \S+/m;

/**
 * `doctor` reads the project's config first, so a broken `saropa_scan.yaml` fails it on a perfectly good machine. `--version`
 * reads nothing from the project: when it answers, the scanner runs and the doctor failure is the project's.
 */
async function confirmFailure(d: SelfCheckDeps, failed: SelfCheckResult): Promise<SelfCheckResult> {
  try {
    const line = VERSION_LINE.exec(await d.versionProbe())?.[0];
    return line ? { verdict: 'ok', detail: `${line} runs, but "Doctor" fails in this project: ${failed.detail}` } : failed;
  } catch (e) {
    // A cancel or busy lock during the second probe leaves the question open; any other failure, a hang included, confirms the first.
    const second = judgeError(e);
    return second.verdict === 'inconclusive' ? second : failed;
  }
}

/** Waits for the discovery under way. Resolves with the reason to give up for now, or undefined when the scanner can be asked. */
async function awaitDiscovery(d: SelfCheckDeps): Promise<string | undefined> {
  const ready = d.scannerReady();
  if (!ready) { return 'scanner discovery has not started'; }
  try {
    await ready;
    return undefined;
  } catch (e) {
    // Timed out, or discovery itself broke (storage or network trouble): neither proves that the scanner cannot run.
    return `scanner discovery did not finish: ${e instanceof Error ? e.message : String(e)}`;
  }
}

/** Runs doctor, and `--version` when that fails. Every path ends in a verdict. */
async function probe(d: SelfCheckDeps): Promise<SelfCheckResult> {
  const first = await d.doctor().then(judgeReport, judgeError);
  return first.verdict === 'cannot-run' ? confirmFailure(d, first) : first;
}

/** What a missing scanner looks like from the `dart run` fallback: no such package, or no Dart at all. */
const NO_SCANNER = /Could not find package\b[^\n]*saropa_scan|spawn [^\n]*\bdart(\.exe|\.bat)? ENOENT/i;

/**
 * True when a setup warning already on screen explains this failure. Any other failure has a cause that warning did not name,
 * so it is still reported.
 */
const alreadyExplained = (d: SelfCheckDeps, detail: string): boolean => d.alreadyWarned() && NO_SCANNER.test(detail);

/** Counts a failure and reports it only once it is believed. */
async function recordFailure(d: SelfCheckDeps, detail: string): Promise<void> {
  // Counted (and, when final, settled) before the warning: an unanswered notification must not make the next window ask again.
  const { attempt, final } = await d.store.fail();
  d.log(`self-check ${d.version}: cannot-run (attempt ${attempt} of ${MAX_FAILED_ATTEMPTS}): ${forLog(detail)}`);
  if (final && !alreadyExplained(d, detail)) { d.warn(detail); }
}

/** Remembers the answer: silent apart from the log unless the scanner has repeatedly failed to run. */
async function conclude(d: SelfCheckDeps, r: SelfCheckResult): Promise<void> {
  if (r.verdict === 'inconclusive') { postpone(d, r.detail); return; }
  if (r.verdict === 'cannot-run') { await recordFailure(d, r.detail); return; }
  await d.store.succeed();
  d.log(`self-check ${d.version}: ok: ${forLog(r.detail)}`);
}

/** The one log shape for "not answered this time". */
const postpone = (d: SelfCheckDeps, reason: string): void => d.log(`self-check postponed: ${forLog(reason)}`);

/** Why an attempt would be pointless or forbidden right now, or undefined. */
function notNow(d: SelfCheckDeps): string | undefined {
  return d.blocker() ?? (d.store.coolingDown() ? 'the last failed attempt is too recent to try again' : undefined);
}

/** Probes while holding the claim, so windows opened together do not both ask (and warn). */
async function probeClaimed(d: SelfCheckDeps): Promise<void> {
  if (!d.store.claim()) { postpone(d, 'another window is checking'); return; }
  try {
    // Asked again under the claim: another window may have answered, or this one may be shutting down.
    const late = notNow(d);
    if (late) { postpone(d, late); return; }
    if (!d.store.settled()) { await conclude(d, await probe(d)); }
  } finally {
    d.store.release();
  }
}

export async function runSelfCheck(d: SelfCheckDeps): Promise<void> {
  if (d.store.settled()) { return; }
  // Discovery is awaited before claiming: a window stuck behind an unanswered dialog must not keep the others from checking.
  const reason = notNow(d) ?? await awaitDiscovery(d);
  if (reason) { postpone(d, reason); return; }
  await probeClaimed(d);
}
