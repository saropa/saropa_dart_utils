/** CliManager wiring for build-from-source: the Workspace Trust gate, re-resolve on trust grant, warnings and state. */
import { beforeEach, describe, expect, it, vi } from 'vitest';
// First, so its mocks are registered ahead of the modules under test.
import { h, makeCtx, prompts, resetHarness } from './helpers/cli-manager-harness';
import { runBuild } from '../cli/cli-build';
import { CliManager } from '../cli/cli-manager';

beforeEach(resetHarness);

describe('CliManager trust gate (security #1)', () => {
  it('never offers or runs a build in an untrusted workspace', async () => {
    const { ctx } = makeCtx({ 'saropaUtils.cli.downloadDeclined': true });
    const r = await new CliManager(ctx, () => undefined).resolve();
    expect(h.planArgs).toEqual([{ trusted: false }]);
    expect(prompts()).toBe(0);
    expect(runBuild).not.toHaveBeenCalled();
    expect(r.source).toBe('dart-run');
    // Activation in an untrusted window logs instead of a popup (scanning is disabled there anyway).
    expect(h.warn).not.toHaveBeenCalled();
  });
  it('re-resolves when trust is granted, and only then offers the build', async () => {
    const { ctx } = makeCtx({ 'saropaUtils.cli.downloadDeclined': true });
    const m = new CliManager(ctx, () => undefined);
    await m.resolve();
    expect(h.grant).toBeTypeOf('function');
    h.trusted = true;
    h.grant?.();
    const r = await m.resolve();
    expect(h.planArgs.map((a) => a.trusted)).toEqual([false, true]);
    expect(prompts()).toBe(1);
    expect(r.source).toBe('built');
  });
  it('the explicit Set Up command in an untrusted workspace says why it cannot run', async () => {
    const { ctx } = makeCtx({ 'saropaUtils.cli.downloadDeclined': true });
    h.info.mockImplementation(async () => undefined);
    await new CliManager(ctx, () => undefined).setup().catch(() => undefined);
    expect(String(h.warn.mock.calls[0]?.[0])).toContain('not trusted');
    // The warning carries every way out; "Set Up" would only repeat it, so the trust editor stands in its place.
    expect(h.warn.mock.calls[0]?.slice(1)).toEqual(['Show Log', 'Manage Workspace Trust', 'Copy Diagnostics']);
    expect(runBuild).not.toHaveBeenCalled();
  });
  it('"Manage Workspace Trust" opens the trust editor', async () => {
    h.warn.mockImplementation(async () => 'Manage Workspace Trust');
    await new CliManager(makeCtx({ 'saropaUtils.cli.downloadDeclined': true }).ctx, () => undefined).setup();
    await vi.waitFor(() => expect(h.exec).toHaveBeenCalledWith('workbench.trust.manage'));
  });
});

describe('CliManager failed-build warning', () => {
  const failBuild = (): void => { vi.mocked(runBuild).mockImplementationOnce(async () => ({ ok: false, reason: 'compile-failed', detail: 'boom' })); };
  const decline = { 'saropaUtils.cli.downloadDeclined': true };

  it('offers the output channel and the diagnostics copy', async () => {
    h.trusted = true; failBuild();
    const showLog = vi.fn();
    h.warn.mockImplementation(async () => 'Show Log');
    await new CliManager(makeCtx({ ...decline }).ctx, () => undefined, showLog).resolve();
    expect(h.warn.mock.calls[0]?.slice(1)).toEqual(['Show Log', 'Copy Diagnostics']);
    await vi.waitFor(() => expect(showLog).toHaveBeenCalledTimes(1));
    expect(h.exec).not.toHaveBeenCalled();
  });
  it('"Copy Diagnostics" passes the build output on', async () => {
    h.trusted = true; failBuild();
    h.warn.mockImplementation(async () => 'Copy Diagnostics');
    await new CliManager(makeCtx({ ...decline }).ctx, () => undefined).resolve();
    await vi.waitFor(() => expect(h.exec).toHaveBeenCalledWith('saropaUtils.copyScannerDiagnostics', { warning: expect.stringContaining('compiling'), failure: 'boom' }));
  });
});

describe('CliManager state read by the startup self-check', () => {
  it('pending() never starts a discovery, so it cannot prompt', async () => {
    h.trusted = true;
    const m = new CliManager(makeCtx().ctx, () => undefined);
    expect(m.pending()).toBeUndefined();
    expect(h.planArgs).toEqual([]);
    const started = m.resolve();
    expect(m.pending()).toBe(started);
    await started;
  });
  it('records that a setup problem was already shown', async () => {
    h.trusted = true;
    h.info.mockImplementation(async () => undefined);
    const m = new CliManager(makeCtx({ 'saropaUtils.cli.downloadDeclined': true }).ctx, () => undefined);
    expect(m.setupProblemShown).toBe(false);
    await m.resolve();
    expect(String(h.warn.mock.calls[0]?.[0])).toContain('declined');
    expect(m.setupProblemShown).toBe(true);
  });
});
