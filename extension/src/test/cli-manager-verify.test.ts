/** Nothing is named as set up or current before it has been launched. */
import { beforeEach, describe, expect, it, vi } from 'vitest';
// First, so its mocks are registered ahead of the modules under test.
import { h, makeCtx, resetHarness } from './helpers/cli-manager-harness';
import { CliManager } from '../cli/cli-manager';

beforeEach(resetHarness);

describe('CliManager Set Up with a scanner that does not run', () => {
  /** Success toasts naming the scanner in use. */
  const successes = (): number => h.info.mock.calls.filter((c) => String(c[0]).startsWith('Saropa Utils: scanner:')).length;

  it('reports the scanner as current only after it ran', async () => {
    h.trusted = true;
    await new CliManager(makeCtx().ctx, () => undefined).setup();
    expect(h.launch.mock.calls[0]?.slice(0, 2)).toEqual([`/store/cli/built-${h.hash}/saropa_scan`, ['--version']]);
    expect(successes()).toBe(1);
    expect(h.warn).not.toHaveBeenCalled();
  });
  it('shows the failure and the remedy, with no "Set Up" and no success message', async () => {
    h.trusted = true;
    h.built.add(`/store/cli/built-${h.hash}/saropa_scan`);
    h.launch.mockResolvedValue({ code: 2, output: 'cannot execute' });
    const log: string[] = [];
    await new CliManager(makeCtx().ctx, (l) => log.push(l)).setup();
    expect(successes()).toBe(0);
    const [text, ...buttons] = h.warn.mock.calls[0] as string[];
    expect(text).toContain('does not run: built from source');
    expect(text).toContain(`Delete the folder /store/cli/built-${h.hash}, then run "Set Up Scanner" again.`);
    expect(buttons).toEqual(['Show Log', 'Copy Diagnostics']);
    expect(log.join('\n')).toContain('--version exited with code 2: cannot execute');
  });
  it('launches nothing in an untrusted workspace', async () => {
    h.built.add('/ext/bin/' + `${process.platform}-${process.arch}/` + (process.platform === 'win32' ? 'saropa_scan.exe' : 'saropa_scan'));
    await new CliManager(makeCtx().ctx, () => undefined).setup();
    expect(h.launch).not.toHaveBeenCalled();
    expect(successes()).toBe(0);
    expect(String(h.warn.mock.calls[0]?.[0])).toContain('not trusted');
  });
});

describe('CliManager success message after a build', () => {
  /** Toasts saying the scanner was set up. */
  const setUp = (): number => h.info.mock.calls.filter((c) => String(c[0]).endsWith('is set up.')).length;
  const unrunnable = (): void => { h.launch.mockResolvedValue({ code: 2, output: 'bad image' }); };
  const decline = { 'saropaUtils.cli.downloadDeclined': true };

  it('comes only after the new binary has run', async () => {
    h.trusted = true;
    let ran: (v: unknown) => void = () => undefined;
    h.launch.mockImplementation(() => new Promise((r) => { ran = r; }));
    const done = new CliManager(makeCtx().ctx, () => undefined).resolve();
    await vi.waitFor(() => expect(h.launch).toHaveBeenCalled());
    expect(setUp()).toBe(0);
    ran({ code: 0, output: 'saropa_scan 0.1.0' });
    await done;
    expect(setUp()).toBe(1);
  });
  it('never comes for a binary that fails to run: the failure warning is the only message', async () => {
    h.trusted = true; unrunnable();
    const m = new CliManager(makeCtx({ ...decline }).ctx, () => undefined);
    await m.resolve();
    expect(setUp()).toBe(0);
    expect(h.warn).toHaveBeenCalledTimes(1);
    expect(String(h.warn.mock.calls[0]?.[0])).toContain('does not run');
    expect(m.setupProblemShown).toBe(true);
  });
  it('Set Up Scanner launches and warns once for a build that does not run, and names no current scanner', async () => {
    h.trusted = true; unrunnable();
    h.info.mockImplementation(async () => undefined);
    await new CliManager(makeCtx({ ...decline }).ctx, () => undefined).setup();
    expect(h.launch).toHaveBeenCalledTimes(1);
    expect(h.warn).toHaveBeenCalledTimes(1);
    // Setup moves on to the fallback, which asks before it is checked; unchecked, nothing is named as current.
    expect(h.info.mock.calls.map((c) => String(c[0]))).toEqual(['Run the Dart fallback once to check that it works?', 'Saropa Utils: the Dart fallback was not checked.']);
  });
  it('Set Up Scanner launches a good new build once', async () => {
    h.trusted = true;
    await new CliManager(makeCtx().ctx, () => undefined).setup();
    expect(h.launch).toHaveBeenCalledTimes(1);
    expect(setUp()).toBe(1);
  });
});
