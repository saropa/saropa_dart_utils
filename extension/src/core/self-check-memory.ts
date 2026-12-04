/**
 * What the startup self-check remembers across windows and activations (pure of vscode; answers live in the extension's
 * globalState, and the claim between windows is a lock file, see claim-lock.ts). Success settles a version at once. A failure may be passing (offline `pub get`, antivirus holding a new binary), so it settles
 * a version only after several attempts spread over time.
 */
import { ClaimLock } from './claim-lock';

/** Extension version with a settled answer: it passed, or it failed often enough. */
export const SELF_CHECK_KEY = 'saropaUtils.selfCheck.settled';
/** Failures counted so far for a version that is not settled. */
export const FAILURES_KEY = 'saropaUtils.selfCheck.failures';
/** Failed activations before a failure is believed, reported once, and no longer retried for that version. */
export const MAX_FAILED_ATTEMPTS = 3;
/** Minimum spacing of counted failures: quick reloads or several windows during one outage are a single piece of evidence. */
export const RETRY_GAP_MS = 5 * 60_000;

/**
 * The part of the extension's globalState used here. Declared locally so this file needs no vscode import and tests can pass
 * a plain object.
 */
export interface Memento { get<T>(key: string): T | undefined; update(key: string, value: unknown): PromiseLike<void> }
/** What differs per window: its clock and the lock that keeps other windows out while it checks. */
export interface Window { now(): number; lock: ClaimLock }
/** Stored between activations. `at` is the last counted failure, which spaces the next one; `version` scopes the count. */
interface Failures { version: string; count: number; at: number }

export interface SelfCheckStore {
  settled(): boolean;
  /** True while the last counted failure is too recent for another attempt to add evidence. */
  coolingDown(): boolean;
  /** True when this window may check now: no other window holds the claim. */
  claim(): boolean;
  release(): void;
  succeed(): Promise<void>;
  /** Counts a failure; `final` means the version is now settled. */
  fail(): Promise<{ attempt: number; final: boolean }>;
}

/** Elapsed time is compared in both directions, so a clock set backwards cannot leave a record fresh forever. */
const recent = (at: number, now: number, ms: number): boolean => Math.abs(now - at) < ms;

/** Failures of an earlier extension version say nothing about this one. */
function failures(m: Memento, version: string): Failures | undefined {
  const f = m.get<Failures>(FAILURES_KEY);
  return f?.version === version ? f : undefined;
}

/** Marks the version as answered and drops the failure count, which no longer matters. */
async function settle(m: Memento, version: string): Promise<void> {
  await m.update(SELF_CHECK_KEY, version);
  await m.update(FAILURES_KEY, undefined);
}

/** Adds one failure; the last allowed one settles the version so the check, and its warning, never repeat. */
async function fail(m: Memento, version: string, w: Window): Promise<{ attempt: number; final: boolean }> {
  const attempt = (failures(m, version)?.count ?? 0) + 1;
  const final = attempt >= MAX_FAILED_ATTEMPTS;
  if (final) { await settle(m, version); } else { await m.update(FAILURES_KEY, { version, count: attempt, at: w.now() }); }
  return { attempt, final };
}

/** The store for one window checking one extension version. */
export function selfCheckStore(m: Memento, version: string, w: Window): SelfCheckStore {
  return {
    settled: () => m.get<string>(SELF_CHECK_KEY) === version,
    coolingDown: () => { const f = failures(m, version); return !!f && recent(f.at, w.now(), RETRY_GAP_MS); },
    claim: () => w.lock.acquire(),
    release: () => w.lock.release(),
    succeed: () => settle(m, version),
    fail: () => fail(m, version, w),
  };
}
