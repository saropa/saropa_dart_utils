/** Startup self-check: time limits, hangs and calls that do not count. */
import { afterAll, beforeEach, describe, expect, it, vi } from 'vitest';
// First, so its vscode mock is registered ahead of the modules under test.
import { age, claims, h, hang, removeFolders, report, resetHarness, settle, setup, type Setup } from './helpers/self-check-harness';
import { SELF_CHECK_DISCOVERY_MS, SELF_CHECK_TIMEOUT_MS, startSelfCheck } from '../cli/self-check-startup';
import { TimeLimitError } from '../core/bounded';
import { judgeError } from '../core/self-check';
import { FAILURES_KEY, MAX_FAILED_ATTEMPTS, SELF_CHECK_KEY } from '../core/self-check-memory';
import { ScanCancelledError, ScannerBusyError } from '../core/types';

beforeEach(resetHarness);
afterAll(removeFolders);

describe('startup self-check time limits', () => {
  it('counts a scanner that hangs as a failed attempt, once both calls ran into the limit', async () => {
    vi.useFakeTimers();
    try {
      const s = setup(hang, { probe: () => new Promise(() => undefined) });
      startSelfCheck(s.host);
      await vi.advanceTimersByTimeAsync(2 * SELF_CHECK_TIMEOUT_MS);
      expect(s.logs).toEqual([`self-check 2.1.2: cannot-run (attempt 1 of ${MAX_FAILED_ATTEMPTS}): no answer within ${SELF_CHECK_TIMEOUT_MS} ms`]);
      expect(s.state[FAILURES_KEY]).toMatchObject({ count: 1 });
      expect(s.state[SELF_CHECK_KEY]).toBeUndefined();
      expect(h.warn).not.toHaveBeenCalled();
      expect(claims(s.storage)).toEqual([]);
      expect(vi.getTimerCount()).toBe(0);
    } finally { vi.useRealTimers(); }
  });
  it('warns once for a scanner that hangs in every activation, and then stops asking', async () => {
    vi.useFakeTimers();
    try {
      const state: Record<string, unknown> = {};
      const all: Setup[] = [];
      for (let i = 0; i < MAX_FAILED_ATTEMPTS + 1; i++) {
        age(state);
        const s = setup(hang, { state, probe: () => new Promise(() => undefined) });
        startSelfCheck(s.host);
        await vi.advanceTimersByTimeAsync(2 * SELF_CHECK_TIMEOUT_MS);
        all.push(s);
      }
      expect(all.map((s) => s.doctor.mock.calls.length)).toEqual([1, 1, 1, 0]);
      expect(h.warn).toHaveBeenCalledTimes(1);
      expect(state[SELF_CHECK_KEY]).toBe('2.1.2');
    } finally { vi.useRealTimers(); }
  });
  it('reads a hanging doctor as a project problem when --version still answers', async () => {
    vi.useFakeTimers();
    try {
      const s = setup(hang, { probe: async () => 'saropa_scan 0.3.0\n' });
      startSelfCheck(s.host);
      await vi.advanceTimersByTimeAsync(SELF_CHECK_TIMEOUT_MS);
      expect(s.state[SELF_CHECK_KEY]).toBe('2.1.2');
      expect(s.logs[0]).toContain('self-check 2.1.2: ok');
    } finally { vi.useRealTimers(); }
  });
  it('does not count a limit reached while discovery was restarted, which may be waiting on a dialog', async () => {
    vi.useFakeTimers();
    try {
      let discovery = Promise.resolve({});
      const s = setup(hang, { pending: () => discovery });
      startSelfCheck(s.host);
      await vi.advanceTimersByTimeAsync(0);
      discovery = new Promise(() => undefined);
      await vi.advanceTimersByTimeAsync(SELF_CHECK_TIMEOUT_MS);
      expect(s.logs).toEqual(['self-check postponed: cancelled']);
      expect(s.state[FAILURES_KEY]).toBeUndefined();
    } finally { vi.useRealTimers(); }
  });
  it('does not count a cancel or a busy scanner', async () => {
    for (const e of [new ScanCancelledError(), new ScannerBusyError('busy')]) {
      const s = setup(async () => { throw e; });
      startSelfCheck(s.host); await settle();
      expect(s.state[FAILURES_KEY]).toBeUndefined();
    }
    expect(judgeError(new TimeLimitError(5)).verdict).toBe('cannot-run');
  });
  it('gives up on discovery that never finishes, such as an unanswered consent dialog, and leaves the version unchecked', async () => {
    vi.useFakeTimers();
    try {
      const s = setup(async () => report(), { pending: () => new Promise(() => undefined) });
      startSelfCheck(s.host);
      await vi.advanceTimersByTimeAsync(SELF_CHECK_DISCOVERY_MS);
      expect(s.logs).toEqual([`self-check postponed: scanner discovery did not finish: no answer within ${SELF_CHECK_DISCOVERY_MS} ms`]);
      expect(s.doctor).not.toHaveBeenCalled();
      expect(s.state).toEqual({});
      expect(vi.getTimerCount()).toBe(0);
      // The run is over, so a later trigger starts a fresh one instead of being swallowed.
      h.grant?.();
      await vi.advanceTimersByTimeAsync(SELF_CHECK_DISCOVERY_MS);
      expect(s.logs).toHaveLength(2);
    } finally { vi.useRealTimers(); }
  });
});
