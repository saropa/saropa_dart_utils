/** A failed download as the manager reports it: shown when the user asked for it, and no deletion advice when no file appears. */
import { beforeEach, describe, expect, it, vi } from 'vitest';
// First, so its mocks are registered ahead of the modules under test.
import { h, makeCtx, resetHarness } from './helpers/cli-manager-harness';
import { runBuild } from '../cli/cli-build';
import { CliManager } from '../cli/cli-manager';

beforeEach(() => {
  resetHarness();
  h.trusted = true;
  h.download.mockResolvedValue({ ok: false, reason: 'failed', message: 'HTTP 404 for manifest' });
  // The build fails, so discovery reaches the download.
  vi.mocked(runBuild).mockImplementation(async () => ({ ok: false, reason: 'compile-failed', detail: 'boom' }));
  h.info.mockImplementation(async () => undefined);
});

const manager = (): CliManager => new CliManager(makeCtx().ctx, () => undefined);
const warnings = (): string[] => h.warn.mock.calls.map((c) => String(c[0]));
const downloadFailures = (): string[] => warnings().filter((t) => t.includes('download failed'));

describe('CliManager failed download', () => {
  it('is only logged when discovery tried it unasked', async () => {
    await manager().resolve();
    expect(h.download).toHaveBeenCalledTimes(1);
    expect(downloadFailures()).toEqual([]);
  });
  for (const [name, run] of [['Download scanner', (m: CliManager) => m.retryDownload()], ['Set Up Scanner', (m: CliManager) => m.setup()]] as const) {
    it(`is shown after "${name}", and not for the next unasked discovery`, async () => {
      const m = manager();
      await run(m);
      expect(downloadFailures()).toEqual(['Saropa Utils: the scanner download failed: HTTP 404 for manifest']);
      h.warn.mockClear();
      m.reset();
      await m.resolve();
      expect(downloadFailures()).toEqual([]);
    });
  }
  it('Set Up Scanner with a download that leaves no file launches nothing and advises no deletion', async () => {
    h.download.mockResolvedValue({ ok: true, exe: '/store/cli/0.1.0/saropa_scan', version: '0.1.0' });
    await manager().setup();
    expect(h.launch).not.toHaveBeenCalled();
    const last = warnings().at(-1);
    expect(last).toContain('no scanner file was found');
    expect(last).not.toContain('Delete');
  });
});
