/** Shared setup of the startup self-check suites: a mocked vscode, hosts with in-memory state and a scripted scanner. */
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { vi } from 'vitest';

const h = vi.hoisted(() => ({
  trusted: true,
  grant: undefined as undefined | (() => void),
  pick: undefined as string | undefined,
  warn: vi.fn(),
  exec: vi.fn(),
}));

vi.mock('vscode', () => ({
  workspace: {
    get isTrusted() { return h.trusted; },
    onDidGrantWorkspaceTrust: (l: () => void) => { h.grant = l; return { dispose: () => { h.grant = undefined; } }; },
  },
  window: { showWarningMessage: (...a: unknown[]) => { h.warn(...a); return Promise.resolve(h.pick); } },
  commands: { executeCommand: (...a: unknown[]) => { h.exec(...a); return Promise.resolve(undefined); } },
  l10n: { t: (s: string) => s },
}));

import { SelfCheckHost, startSelfCheck } from '../../cli/self-check-startup';
import { FAILURES_KEY, MAX_FAILED_ATTEMPTS, RETRY_GAP_MS } from '../../core/self-check-memory';
import { CancelToken, ScanCancelledError } from '../../core/types';

const report = (blockers = 0): string => JSON.stringify({ scanner: '0.3.0', ok: blockers === 0, blockers, warnings: 0, checks: [] });
const settle = (): Promise<void> => new Promise((r) => { setTimeout(r, 0); });

interface Setup { host: SelfCheckHost; state: Record<string, unknown>; logs: string[]; doctor: ReturnType<typeof vi.fn>; storage: string }

/** Every extension storage folder made here, removed at the end. */
const folders: string[] = [];
const newStorage = (): string => { const d = fs.mkdtempSync(path.join(os.tmpdir(), 'saropa-self-')); folders.push(d); return d; };
/** Claim files present in a storage folder. */
const claims = (storage: string): string[] => fs.readdirSync(storage).filter((f) => f.includes('.claim.'));
/** Another window's claim, last written `ageMs` ago. */
function otherClaim(storage: string, ageMs: number, version = '2.1.2'): string {
  const file = path.join(storage, `self-check-${version}.claim.0`);
  fs.writeFileSync(file, 'other');
  const then = new Date(Date.now() - ageMs);
  fs.utimesSync(file, then, then);
  return file;
}
/** Each suite file registers this, so the folders it made are removed with it. */
const removeFolders = (): void => folders.forEach((d) => fs.rmSync(d, { recursive: true, force: true }));

/** What a test changes about the default host. */
interface Over { state?: Record<string, unknown>; root?: string; version?: string; warned?: boolean; pending?: () => Promise<unknown> | undefined; probe?: () => Promise<string>; storage?: string }

/** A host with in-memory globalState; `doctor` decides what the scanner does. */
function setup(doctor: (t: CancelToken) => Promise<string>, over: Over = {}): Setup {
  const state = over.state ?? {};
  const logs: string[] = [];
  const spy = vi.fn((_root: string, t: CancelToken) => doctor(t));
  const storage = over.storage ?? newStorage();
  // Like CliManager.pending(), the same discovery is handed out until something restarts it.
  const discovery = Promise.resolve({ source: 'bundled' });
  const host = {
    ctx: { extension: { packageJSON: { version: over.version ?? '2.1.2' } }, globalStorageUri: { fsPath: storage },
      globalState: { get: (k: string) => state[k], update: async (k: string, v: unknown) => { state[k] = v; } } },
    cli: { pending: over.pending ?? (() => discovery), setupProblemShown: over.warned ?? false },
    // By default `--version` fails the same way doctor does: a scanner that cannot run at all.
    client: { doctor: spy, version: over.probe ?? (() => Promise.reject(new Error('cannot launch'))) }, root: () => over.root ?? '/w', log: (l: string) => logs.push(l),
  } as unknown as SelfCheckHost;
  return { host, state, logs, doctor: spy, storage };
}

/** Moves the counted failure into the past, as if the next activation came well after it. */
function age(state: Record<string, unknown>): void {
  const f = state[FAILURES_KEY] as { at: number } | undefined;
  if (f) { f.at -= RETRY_GAP_MS; }
}

/** One activation after another, spaced out; returns the host of each. */
async function activations(count: number, make: () => Setup, state: Record<string, unknown>): Promise<Setup[]> {
  const all: Setup[] = [];
  for (let i = 0; i < count; i++) {
    age(state);
    const s = make();
    startSelfCheck(s.host); await settle();
    all.push(s);
  }
  return all;
}

/** A doctor that only ends when its token is cancelled. */
const hang = (t: CancelToken): Promise<string> => new Promise((_r, reject) => { t.onCancel(() => reject(new ScanCancelledError())); });

const broken = async (): Promise<string> => { throw new Error('spawn dart EBUSY'); };

/** One failure short of the limit, long enough ago to try again. */
const lastChance = (): Record<string, unknown> => ({ [FAILURES_KEY]: { version: '2.1.2', count: MAX_FAILED_ATTEMPTS - 1, at: Date.now() - RETRY_GAP_MS } });

/** A trusted window with nothing picked and no calls recorded. */
function resetHarness(): void { h.trusted = true; h.grant = undefined; h.pick = undefined; h.warn.mockClear(); h.exec.mockClear(); }

export { activations, age, broken, claims, h, hang, lastChance, newStorage, otherClaim, removeFolders, report, resetHarness, settle, setup };
export type { Setup };
