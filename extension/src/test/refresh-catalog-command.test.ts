/** The "Refresh Catalog" command handler in commands.ts: which notification is shown, and what reaches the output channel. */
import { beforeEach, describe, expect, it, vi } from 'vitest';

const h = vi.hoisted(() => ({
  commands: new Map<string, () => Promise<void>>(),
  info: vi.fn(),
  error: vi.fn(),
  warn: vi.fn(() => Promise.resolve(undefined)),
}));

vi.mock('vscode', () => {
  /** Stands in for the classes other modules extend or construct while being imported. */
  class Stub {}
  return {
    commands: { registerCommand: (id: string, fn: () => Promise<void>) => { h.commands.set(id, fn); return { dispose: () => undefined }; }, executeCommand: async () => undefined },
    window: { showInformationMessage: h.info, showErrorMessage: h.error, showWarningMessage: h.warn },
    // A marking translator: proves the text went through l10n rather than being passed along raw.
    // Placeholders are filled as VS Code does, so an argument that never reaches the message fails the assertion.
    l10n: { t: (s: string, ...args: string[]) => `l10n:${s.replace(/\{(\d+)\}/g, (_m, i) => args[Number(i)])}` },
    TreeItem: Stub, EventEmitter: Stub, Uri: Stub, ThemeIcon: Stub, ThemeColor: Stub,
    TreeItemCollapsibleState: { None: 0, Collapsed: 1, Expanded: 2 },
    CodeActionKind: { QuickFix: {}, SourceFixAll: { append: () => ({}) } },
  };
});

import { CommandDeps, registerCommands } from '../commands';
import { CATALOG_NOT_REGENERATED } from '../core/scanner-client';
import { UntrustedWorkspaceError } from '../core/trust';

/** Registers the commands over a client whose refresh does `refresh`, runs "Refresh Catalog", returns the output lines. */
async function runRefresh(refresh: () => Promise<string>): Promise<string[]> {
  const lines: string[] = [];
  registerCommands({ ctx: { subscriptions: [] }, client: { refreshCatalog: refresh }, root: () => '/w',
    output: { appendLine: (l: string) => lines.push(l) } } as unknown as CommandDeps);
  await h.commands.get('saropaUtils.refreshCatalog')?.();
  return lines;
}

beforeEach(() => { h.commands.clear(); h.info.mockClear(); h.error.mockClear(); h.warn.mockClear(); });

describe('saropaUtils.refreshCatalog notification', () => {
  it('says nothing was regenerated, and replaces the marker in the output channel', async () => {
    const lines = await runRefresh(async () => `${CATALOG_NOT_REGENERATED}\n3 matchable rules`);
    const notice = h.info.mock.calls[0]?.[0] as string;
    expect(notice).toMatch(/^l10n:Saropa Utils: Catalog not regenerated/);
    expect(lines).toEqual([`${notice}\n3 matchable rules`]);
  });
  it('says refreshed after a real regeneration, keeping the CLI output', async () => {
    const lines = await runRefresh(async () => 'wrote 3 rules');
    expect(h.info).toHaveBeenCalledWith('l10n:Saropa catalog refreshed.');
    expect(lines).toEqual(['wrote 3 rules']);
  });
  it('shows an error, and no success notice, for any other failure', async () => {
    await runRefresh(async () => { throw new Error('disk full'); });
    expect(h.error).toHaveBeenCalledWith('l10n:Catalog refresh failed: disk full');
    expect(h.info).not.toHaveBeenCalled();
  });
  it('leaves an untrusted refusal to the trust prompt', async () => {
    await runRefresh(async () => { throw new UntrustedWorkspaceError(); });
    expect(h.warn).toHaveBeenCalledTimes(1);
    expect(h.error).not.toHaveBeenCalled();
  });
});
