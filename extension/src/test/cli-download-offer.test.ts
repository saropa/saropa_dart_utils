/** The download offer's three outcomes as the CLI manager sees them: installed, declined (remembered) and failed (logged). */
import { beforeEach, describe, expect, it, vi } from 'vitest';

const h = vi.hoisted(() => ({ info: vi.fn(), warn: vi.fn(), result: {} as Record<string, unknown> }));

vi.mock('vscode', () => ({
  window: { showInformationMessage: (...a: unknown[]) => h.info(...a), showWarningMessage: (...a: unknown[]) => h.warn(...a) },
  l10n: { t: (s: string, ...a: unknown[]) => s.replace(/\{(\d+)\}/g, (_m, i: string) => String(a[Number(i)])) },
}));
vi.mock('../cli/cli-node', () => ({ nodeDownloadIo: () => ({}) }));
vi.mock('../cli/cli-manifest', () => ({ describeAsset: () => '', manifestUrl: () => '', downloadCli: async () => h.result }));

import { DECLINED_KEY, DownloadOffer, offerDownloadedCli } from '../cli/cli-download-offer';

function offer(requested = false): { o: DownloadOffer; state: Record<string, unknown>; logs: string[] } {
  const state: Record<string, unknown> = {};
  const logs: string[] = [];
  const ctx = { globalStorageUri: { fsPath: '/store' }, globalState: { update: async (k: string, v: unknown) => { state[k] = v; } } };
  return { o: { ctx, log: (l: string) => logs.push(l), version: '0.1.0', requested, showLog: () => undefined } as unknown as DownloadOffer, state, logs };
}

beforeEach(() => { h.info.mockReset(); h.warn.mockReset(); });

describe('scanner download offer', () => {
  it('reports success and says so', async () => {
    h.result = { ok: true, version: '0.1.0' };
    const t = offer();
    await expect(offerDownloadedCli(t.o)).resolves.toBe(true);
    expect(h.info).toHaveBeenCalledWith('Saropa Utils: scanner 0.1.0 downloaded and verified.');
  });
  it('remembers a decline', async () => {
    h.result = { ok: false, reason: 'declined', message: 'no' };
    const t = offer();
    await expect(offerDownloadedCli(t.o)).resolves.toBe(false);
    expect(t.state[DECLINED_KEY]).toBe(true);
  });
  it('logs a failure without remembering it', async () => {
    h.result = { ok: false, reason: 'http', message: '404' };
    const t = offer();
    await expect(offerDownloadedCli(t.o)).resolves.toBe(false);
    expect(t.state).toEqual({});
    expect(t.logs).toContain('cli download failed: 404');
    expect(h.warn).not.toHaveBeenCalled();
  });
  it('warns about a failed download the user asked for, a missing manifest included', async () => {
    h.result = { ok: false, reason: 'failed', message: 'HTTP 404 for https://example.com/saropa_scan-manifest.json' };
    await expect(offerDownloadedCli(offer(true).o)).resolves.toBe(false);
    expect(h.warn).toHaveBeenCalledWith('Saropa Utils: the scanner download failed: HTTP 404 for https://example.com/saropa_scan-manifest.json', 'Show Log', 'Copy Diagnostics');
  });
  it('does not warn about a decline the user chose', async () => {
    h.result = { ok: false, reason: 'declined', message: 'no' };
    await offerDownloadedCli(offer(true).o);
    expect(h.warn).not.toHaveBeenCalled();
  });
});
