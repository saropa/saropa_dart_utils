/** Politeness policy (pure): exit-75 backoff, busy-machine decision, CLI capability flags, version compatibility. */
import { CliSource } from './cli-discovery';
import { constraintAllows } from '../versions/semver';

/** The CLI's single-flight lock: another scan holds it. */
export const EXIT_BUSY = 75;
/** The extension never runs two scans at once in a window; across windows the CLI lock decides. Not configurable on purpose:
 * two concurrent scans only fight over CPU and the cache directory and make a heavy machine (e.g. with Saropa Lints running) slower. */
export const MAX_PARALLEL_SCANS = 1;

/** Exponential backoff 2s, 4s, 8s ... capped at 30s, with up to 25% jitter (`random` injected for tests). Never zero, so no hot loop. */
export function backoffDelayMs(attempt: number, random: () => number = Math.random): number {
  const base = Math.min(30_000, 2000 * 2 ** Math.max(0, attempt));
  return Math.round(base + base * 0.25 * Math.min(1, Math.max(0, random())));
}
/** About 10 minutes of waiting in total before giving up with a clear error. */
export const MAX_BUSY_ATTEMPTS = 24;

export interface MachineState { load1: number; cores: number; freeBytes: number; minFreeMb: number; lintsActive: boolean; polite: boolean }
export type BusyVerdict = { busy: false } | { busy: true; reason: string };

/** Busy when the 1-minute load exceeds 70% of cores (50% while Saropa Lints runs) or free memory is under the floor. `load1` must already be a real figure: on Windows `os.loadavg()` is always 0, so the caller passes the sampled CPU usage times cores (cpu-sampler.ts). */
export function machineBusy(s: MachineState): BusyVerdict {
  if (!s.polite) { return { busy: false }; }
  const limit = s.cores * (s.lintsActive ? 0.5 : 0.7);
  if (s.load1 > limit) { return { busy: true, reason: `load ${s.load1.toFixed(1)} is above ${limit.toFixed(1)}${s.lintsActive ? ' (Saropa Lints is running)' : ''}` }; }
  if (s.minFreeMb > 0 && s.freeBytes < s.minFreeMb * 1048576) { return { busy: true, reason: `free memory is below ${s.minFreeMb} MB` }; }
  return { busy: false };
}

/** Flags the installed CLI understands, from the text of `saropa_scan scan --help`. */
export interface CliCapabilities { priority: boolean; lock: boolean; jobsAuto: boolean; maxMemory: boolean; deferIfBusy: boolean }
export const NO_CAPABILITIES: CliCapabilities = { priority: false, lock: false, jobsAuto: false, maxMemory: false, deferIfBusy: false };

export function parseCapabilities(help: string): CliCapabilities {
  const has = (flag: string): boolean => new RegExp(`(^|\\s)--${flag}(\\s|=|$)`, 'm').test(help);
  const jobsLine = help.split(/\r?\n/).find((l) => /--jobs\b/.test(l)) ?? '';
  return { priority: has('priority'), lock: has('lock'), jobsAuto: /\bauto\b/.test(jobsLine), maxMemory: has('max-memory'), deferIfBusy: has('defer-if-busy') };
}

/** Extra args for a polite run. Unknown flags are omitted (an unknown flag would make the CLI exit 2). */
export function politeArgs(c: CliCapabilities, polite: boolean, userJobs: number): string[] {
  if (!polite) { return []; }
  const out: string[] = [];
  if (c.priority) { out.push('--priority', 'low'); }
  if (c.jobsAuto && userJobs <= 0) { out.push('--jobs', 'auto'); }
  if (c.lock) { out.push('--lock', 'wait'); }
  return out;
}

/** `scannerVersion` X.Y.Z -> `>=X.Y.Z <X.(Y+1).0` (0.x minors may break) or `<(X+1).0.0` from 1.0 on. */
export function rangeFromScannerVersion(v: string | undefined): string | undefined {
  const m = v ? /^(\d+)\.(\d+)\.(\d+)/.exec(v) : null;
  if (!m) { return undefined; }
  const [, a, b] = m;
  return `>=${m[0]} <${a === '0' ? `0.${Number(b) + 1}.0` : `${Number(a) + 1}.0.0`}`;
}

/** The extension's tested range for the CLI (see rangeFromScannerVersion). Unknown version or range counts as compatible. */
export function cliCompatible(version: string | undefined, range: string | undefined): boolean {
  if (!version || !range) { return true; }
  return constraintAllows(range, version) !== false;
}

export const describeCli = (source: CliSource, display: string, version?: string): string => `${display}${version ? `, version ${version}` : ''}`;

export interface BusyRetryDeps<T> {
  /** One attempt; `code` 75 means "another scan holds the lock". */
  attempt(): Promise<{ code: number; value: T }>;
  /** Resolves after `ms`, or immediately when cancelled. */
  sleep(ms: number): Promise<void>;
  cancelled(): boolean;
  onWait(attempt: number, delayMs: number): void;
  random?: () => number;
}

/** Retries while the CLI answers 75, with growing delays; stops on cancel or after MAX_BUSY_ATTEMPTS and returns the last result. Never a hot loop. */
export async function retryWhileBusy<T>(d: BusyRetryDeps<T>): Promise<{ code: number; value: T; gaveUp: boolean }> {
  for (let n = 0; ; n++) {
    const r = await d.attempt();
    if (r.code !== EXIT_BUSY || d.cancelled()) { return { ...r, gaveUp: false }; }
    if (n >= MAX_BUSY_ATTEMPTS) { return { ...r, gaveUp: true }; }
    const delay = backoffDelayMs(n, d.random);
    d.onWait(n, delay);
    await d.sleep(delay);
    if (d.cancelled()) { return { ...r, gaveUp: false }; }
  }
}
