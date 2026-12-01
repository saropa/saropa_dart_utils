import { beforeEach, describe, expect, it, vi } from 'vitest';

const warn = vi.fn(() => Promise.resolve('Manage Workspace Trust'));
const exec = vi.fn(() => Promise.resolve(undefined));
vi.mock('vscode', () => ({ window: { showWarningMessage: (...a: unknown[]) => (warn as (...x: unknown[]) => unknown)(...a) }, commands: { executeCommand: (...a: unknown[]) => (exec as (...x: unknown[]) => unknown)(...a) } }));

import { UNTRUSTED_MESSAGE, UntrustedWorkspaceError } from '../core/trust';
import { handleUntrusted } from '../core/trust-prompt';

describe('untrusted refusal handling for doctor / refreshCatalog', () => {
  beforeEach(() => { warn.mockClear(); exec.mockClear(); });
  it('shows the friendly Manage Workspace Trust prompt and reports handled', async () => {
    expect(handleUntrusted(new UntrustedWorkspaceError())).toBe(true);
    expect(warn).toHaveBeenCalledWith(UNTRUSTED_MESSAGE, 'Manage Workspace Trust');
    await Promise.resolve(); await Promise.resolve();
    expect(exec).toHaveBeenCalledWith('workbench.trust.manage');
  });
  it('leaves every other error to the caller', () => {
    expect(handleUntrusted(new Error('boom'))).toBe(false);
    expect(warn).not.toHaveBeenCalled();
  });
});
