/** "Copy Diagnostics": what reaches the clipboard, redaction, the visible outcome, and that a stuck scanner cannot hang it. */
import { beforeEach, describe, expect, it, vi } from 'vitest';

const h = vi.hoisted(() => ({
  clip: vi.fn(),
  info: vi.fn(),
  error: vi.fn(),
  commands: new Map<string, (a?: unknown) => Promise<void>>(),
  cancel: undefined as undefined | (() => void),
}));

// The account record is faked too: the machine running the tests must not leak its own name into them.
vi.mock('os', async (orig) => ({ ...(await orig<typeof import('os')>()), homedir: () => '/home/jane', release: () => '9.9', userInfo: () => ({ username: 'jane', homedir: '/home/jane' }) }));
vi.mock('vscode', () => ({
  env: { clipboard: { writeText: (s: string) => h.clip(s) } },
  window: {
    showInformationMessage: (...a: unknown[]) => h.info(...a),
    showErrorMessage: (...a: unknown[]) => h.error(...a),
    withProgress: (_o: unknown, task: (p: unknown, t: unknown) => unknown) => task({ report: () => undefined }, { onCancellationRequested: (l: () => void) => { h.cancel = l; } }),
  },
  commands: { registerCommand: (id: string, fn: (a?: unknown) => Promise<void>) => { h.commands.set(id, fn); return { dispose: () => undefined }; } },
  ProgressLocation: { Notification: 15 },
  l10n: { t: (s: string, ...a: unknown[]) => s.replace(/\{(\d+)\}/g, (_m, i: string) => String(a[Number(i)])) },
}));

import { DIAGNOSTICS_DISCOVERY_MS, DIAGNOSTICS_TIMEOUT_MS, DiagnosticsHost, registerCopyDiagnostics } from '../cli/copy-diagnostics';
import { COPY_DIAGNOSTICS_COMMAND } from '../core/ids';
import { CancelToken, ScanCancelledError } from '../core/types';

const report = JSON.stringify({ root: '/home/jane/app', scanner: '0.3.0', ok: true, blockers: 0, warnings: 0, checks: [] });
const resolution = { source: 'built', display: 'built from source (/home/jane/store/saropa_scan)', args: [] };

interface Over { doctor?: (r: string, t: CancelToken) => Promise<string>; pending?: () => Promise<unknown> | undefined; root?: string }

function setup(over: Over = {}): { doctor: ReturnType<typeof vi.fn>; run: (about?: unknown) => Promise<void> } {
  const doctor = vi.fn(over.doctor ?? (async () => report));
  registerCopyDiagnostics({
    ctx: { extension: { packageJSON: { version: '2.1.2' } } },
    cli: { pending: over.pending ?? (() => Promise.resolve(resolution)) },
    client: { doctor, version: async () => 'saropa_scan 0.3.0\n' },
    root: () => over.root ?? '/home/jane/app',
  } as unknown as DiagnosticsHost);
  return { doctor, run: (about) => h.commands.get(COPY_DIAGNOSTICS_COMMAND)!(about) };
}

const copied = (): string => String(h.clip.mock.calls[0]?.[0]);
/** A doctor that only ends when its token is cancelled. */
const hang = (_r: string, t: CancelToken): Promise<string> => new Promise((_res, reject) => { t.onCancel(() => reject(new ScanCancelledError())); });

beforeEach(() => { h.clip.mockReset(); h.info.mockReset(); h.error.mockReset(); h.commands.clear(); h.cancel = undefined; });

describe('copy scanner diagnostics', () => {
  it('copies versions, origin, OS and the doctor report with the home directory redacted, then confirms', async () => {
    await setup().run({ warning: 'cannot run', failure: 'spawn /home/jane/x EACCES' });
    const text = copied();
    for (const part of ['extension version: 2.1.2', `os: ${process.platform} 9.9 ${process.arch}`, 'scanner source: built: built from source (~/store/saropa_scan)',
      'scanner version: 0.3.0', 'warning:\ncannot run', 'spawn ~/x EACCES', 'saropa_scan doctor 0.3.0 (root ~/app)']) { expect(text).toContain(part); }
    expect(text).not.toContain('jane');
    expect(h.info).toHaveBeenCalledWith('Saropa Utils: scanner diagnostics copied to the clipboard.');
    expect(h.error).not.toHaveBeenCalled();
  });
  it('removes the bare account name and secrets from scanner output', async () => {
    await setup({ doctor: async () => { throw new Error('owner jane: fetch https://u:p@host/x token=abc123 failed'); } }).run();
    expect(copied()).toContain('owner <user>: fetch https://<redacted>@host/x token=<redacted> failed');
  });
  it('copies the doctor error and still reports the version', async () => {
    await setup({ doctor: async () => { throw new Error('cannot read /home/jane/app/saropa_scan.yaml'); } }).run();
    expect(copied()).toContain('error: cannot read ~/app/saropa_scan.yaml');
    expect(copied()).toContain('scanner version: saropa_scan 0.3.0');
    expect(h.info).toHaveBeenCalledTimes(1);
  });
  it('does not run the scanner without a workspace folder', async () => {
    const s = setup({ root: '' });
    await s.run();
    expect(s.doctor).not.toHaveBeenCalled();
    expect(copied()).toContain('not run: no workspace folder is open');
  });
  it('does not wait behind a discovery stuck on a dialog', async () => {
    vi.useFakeTimers();
    try {
      const s = setup({ pending: () => new Promise(() => undefined) });
      const done = s.run();
      await vi.advanceTimersByTimeAsync(DIAGNOSTICS_DISCOVERY_MS);
      await done;
      expect(s.doctor).not.toHaveBeenCalled();
      expect(copied()).toContain('discovery did not finish');
      expect(copied()).toContain('not run: scanner discovery has not finished');
    } finally { vi.useRealTimers(); }
  });
  it('copies what is known when the doctor run hits the time limit', async () => {
    vi.useFakeTimers();
    try {
      const done = setup({ doctor: hang }).run();
      await vi.advanceTimersByTimeAsync(DIAGNOSTICS_TIMEOUT_MS);
      await done;
      expect(copied()).toContain('error: cancelled');
      expect(copied()).toContain('scanner source: built');
      expect(vi.getTimerCount()).toBe(0);
    } finally { vi.useRealTimers(); }
  });
  it('copies what is known when the progress notification is cancelled', async () => {
    const done = setup({ doctor: hang }).run();
    await new Promise((r) => { setTimeout(r, 0); });
    h.cancel?.();
    await done;
    expect(copied()).toContain('error: cancelled');
    expect(h.info).toHaveBeenCalledTimes(1);
  });
  it('starts no scanner call when cancelled while discovery is still resolving', async () => {
    let ready: (v: unknown) => void = () => undefined;
    const s = setup({ pending: () => new Promise((r) => { ready = r; }) });
    const done = s.run();
    h.cancel?.();
    ready(resolution);
    await done;
    expect(s.doctor).not.toHaveBeenCalled();
    expect(copied()).toContain('not run: cancelled or timed out');
  });
  it('ends the wait for a pending discovery as soon as it is cancelled, without waiting for the deadline', async () => {
    vi.useFakeTimers();
    try {
      const s = setup({ pending: () => new Promise(() => undefined) });
      const done = s.run();
      h.cancel?.();
      // No timer is advanced: only the cancel can end the wait.
      await done;
      expect(s.doctor).not.toHaveBeenCalled();
      expect(copied()).toContain('discovery did not finish');
      expect(copied()).toContain('not run: cancelled or timed out');
      expect(vi.getTimerCount()).toBe(0);
    } finally { vi.useRealTimers(); }
  });
  it('shows a redacted error instead of a confirmation when the clipboard fails', async () => {
    h.clip.mockImplementation(async () => { throw new Error('denied for /home/jane'); });
    await setup().run();
    expect(h.error).toHaveBeenCalledWith('Saropa Utils: scanner diagnostics could not be copied: denied for ~');
    expect(h.info).not.toHaveBeenCalled();
  });
});
