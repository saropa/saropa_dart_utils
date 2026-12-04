/** Startup self-check: verdicts and what is remembered per extension version. */
import { afterAll, beforeEach, describe, expect, it } from 'vitest';
// First, so its vscode mock is registered ahead of the modules under test.
import { activations, broken, h, removeFolders, report, resetHarness, settle, setup } from './helpers/self-check-harness';
import { startSelfCheck } from '../cli/self-check-startup';
import { judgeError, judgeReport } from '../core/self-check';
import { FAILURES_KEY, MAX_FAILED_ATTEMPTS, SELF_CHECK_KEY } from '../core/self-check-memory';
import { UntrustedWorkspaceError } from '../core/trust';
import { ScanCancelledError, ScannerBusyError } from '../core/types';

beforeEach(resetHarness);
afterAll(removeFolders);

describe('self-check verdicts', () => {
  it('treats any doctor report as a scanner that runs, blockers included', () => {
    expect(judgeReport(report()).verdict).toBe('ok');
    expect(judgeReport(report(2))).toMatchObject({ verdict: 'ok', detail: expect.stringContaining('2 project blocker') });
  });
  it('finds the report behind build notices from dart run', () => {
    expect(judgeReport(`Building package executable...\n${report()}`).verdict).toBe('ok');
  });
  it('treats output that is no report as cannot-run', () => {
    expect(judgeReport('').verdict).toBe('cannot-run');
    expect(judgeReport('command not found').verdict).toBe('cannot-run');
  });
  it('leaves the question open for cancel, busy and untrusted, and only those', () => {
    for (const e of [new ScanCancelledError(), new ScannerBusyError('busy'), new UntrustedWorkspaceError()]) {
      expect(judgeError(e).verdict).toBe('inconclusive');
    }
    expect(judgeError(new Error('spawn dart ENOENT')).verdict).toBe('cannot-run');
  });
});

describe('startup self-check', () => {
  it('is silent on success apart from one log line, and remembers the version', async () => {
    const s = setup(async () => report());
    startSelfCheck(s.host);
    await settle();
    expect(h.warn).not.toHaveBeenCalled();
    expect(s.logs).toEqual(['self-check 2.1.2: ok: scanner 0.3.0 runs']);
    expect(s.state[SELF_CHECK_KEY]).toBe('2.1.2');
  });
  it('runs once per version and again after an update', async () => {
    const state = {};
    const first = setup(async () => report(), { state });
    startSelfCheck(first.host); await settle();
    const same = setup(async () => report(), { state });
    startSelfCheck(same.host); await settle();
    expect(same.doctor).not.toHaveBeenCalled();
    const updated = setup(async () => report(), { state, version: '2.2.0' });
    startSelfCheck(updated.host); await settle();
    expect(updated.doctor).toHaveBeenCalledTimes(1);
  });
  it('does not settle or warn on a first failure, and a later success settles it', async () => {
    const state: Record<string, unknown> = {};
    const first = setup(broken, { state });
    startSelfCheck(first.host); await settle();
    expect(h.warn).not.toHaveBeenCalled();
    expect(state[SELF_CHECK_KEY]).toBeUndefined();
    expect(first.logs[0]).toContain(`attempt 1 of ${MAX_FAILED_ATTEMPTS}`);
    const [later] = await activations(1, () => setup(async () => report(), { state }), state);
    expect(later.doctor).toHaveBeenCalledTimes(1);
    expect(state[SELF_CHECK_KEY]).toBe('2.1.2');
    expect(state[FAILURES_KEY]).toBeUndefined();
  });
  it('warns once after the bounded number of failed activations, then stops asking', async () => {
    const state: Record<string, unknown> = {};
    const all = await activations(MAX_FAILED_ATTEMPTS + 2, () => setup(broken, { state }), state);
    expect(h.warn).toHaveBeenCalledTimes(1);
    expect(h.warn.mock.calls[0]).toEqual([expect.stringContaining('cannot run on this machine'), 'Show Log', 'Set Up', 'Copy Diagnostics']);
    expect(all.map((s) => s.doctor.mock.calls.length)).toEqual([1, 1, 1, 0, 0]);
    expect(all[0].logs[0]).toContain('spawn dart EBUSY');
    expect(h.exec).not.toHaveBeenCalled();
  });
  it('does not count activations that follow a failure too closely', async () => {
    const state: Record<string, unknown> = {};
    startSelfCheck(setup(broken, { state }).host); await settle();
    const soon = setup(broken, { state });
    startSelfCheck(soon.host); await settle();
    expect(soon.doctor).not.toHaveBeenCalled();
    expect(state[FAILURES_KEY]).toMatchObject({ count: 1 });
    expect(soon.logs[0]).toContain('too recent');
  });
  it('starts counting again for a new extension version', async () => {
    const state: Record<string, unknown> = { [FAILURES_KEY]: { version: '2.1.1', count: 2, at: Date.now() } };
    startSelfCheck(setup(broken, { state }).host); await settle();
    expect(state[FAILURES_KEY]).toMatchObject({ version: '2.1.2', count: 1 });
    expect(h.warn).not.toHaveBeenCalled();
  });
});
