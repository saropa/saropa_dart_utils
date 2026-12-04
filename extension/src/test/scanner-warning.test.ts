/** Buttons on the scanner warnings: an action that throws must still end in something the user sees. */
import { beforeEach, describe, expect, it, vi } from 'vitest';

const h = vi.hoisted(() => ({ pick: undefined as string | undefined, error: vi.fn(), exec: vi.fn() }));

vi.mock('vscode', () => ({
  window: { showWarningMessage: () => Promise.resolve(h.pick), showErrorMessage: (...a: unknown[]) => h.error(...a) },
  commands: { executeCommand: (...a: unknown[]) => h.exec(...a) },
  l10n: { t: (s: string, ...a: unknown[]) => s.replace(/\{(\d+)\}/g, (_m, i: string) => String(a[Number(i)])) },
}));

import { warnBuildFailed, warnWithScannerActions } from '../cli/scanner-warning';

beforeEach(() => { h.pick = undefined; h.error.mockReset(); h.exec.mockReset(); });

describe('scanner warning actions', () => {
  for (const button of ['Show Log', 'Set Up', 'Copy Diagnostics']) {
    it(`shows an error when "${button}" fails`, async () => {
      h.pick = button;
      h.exec.mockImplementation(async () => { throw new Error('boom'); });
      await expect(warnWithScannerActions('warning')).resolves.toBeUndefined();
      expect(h.error).toHaveBeenCalledWith(`Saropa Utils: "${button}" failed: boom`);
    });
  }
  it('shows an error when opening the output channel throws', async () => {
    h.pick = 'Show Log';
    await warnBuildFailed('warning', 'failure', () => { throw new Error('closed'); });
    expect(h.error).toHaveBeenCalledWith('Saropa Utils: "Show Log" failed: closed');
  });
  it('does nothing when the warning is dismissed', async () => {
    await warnWithScannerActions('warning');
    await warnBuildFailed('warning', 'failure', () => { throw new Error('closed'); });
    expect(h.exec).not.toHaveBeenCalled();
    expect(h.error).not.toHaveBeenCalled();
  });
});
