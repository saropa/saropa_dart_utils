/** Startup self-check: trust gating, waiting for discovery and deactivation. */
import { afterAll, beforeEach, describe, expect, it } from 'vitest';
// First, so its vscode mock is registered ahead of the modules under test.
import { h, hang, removeFolders, report, resetHarness, settle, setup } from './helpers/self-check-harness';
import { startSelfCheck } from '../cli/self-check-startup';
import { SELF_CHECK_KEY } from '../core/self-check-memory';

beforeEach(resetHarness);
afterAll(removeFolders);

describe('startup self-check triggers and shutdown', () => {
  it('never runs or prompts in an untrusted workspace, then checks when trust is granted', async () => {
    h.trusted = false;
    const s = setup(async () => report());
    startSelfCheck(s.host); await settle();
    expect(s.doctor).not.toHaveBeenCalled();
    expect(h.warn).not.toHaveBeenCalled();
    expect(s.state[SELF_CHECK_KEY]).toBeUndefined();
    h.trusted = true; h.grant?.(); await settle();
    expect(s.state[SELF_CHECK_KEY]).toBe('2.1.2');
  });
  it('is postponed with no folder, no started discovery, or a failed discovery', async () => {
    for (const over of [{ root: '' }, { pending: () => undefined }, { pending: () => Promise.reject(new Error('disk')) }]) {
      const s = setup(async () => report(), over);
      startSelfCheck(s.host); await settle();
      expect(s.doctor).not.toHaveBeenCalled();
      expect(s.state[SELF_CHECK_KEY]).toBeUndefined();
      expect(s.logs[0]).toContain('self-check postponed');
    }
  });
  it('returns before discovery finishes, and waits for it before running doctor', async () => {
    let ready: () => void = () => undefined;
    const pending = new Promise<void>((r) => { ready = r; });
    const s = setup(async () => report(), { pending: () => pending });
    startSelfCheck(s.host); await settle();
    expect(s.doctor).not.toHaveBeenCalled();
    ready(); await settle();
    expect(s.doctor).toHaveBeenCalledTimes(1);
  });
  it('deactivation cancels a running check without recording a verdict', async () => {
    const s = setup(hang);
    const d = startSelfCheck(s.host); await settle();
    d.dispose(); await settle();
    expect(s.state[SELF_CHECK_KEY]).toBeUndefined();
    expect(h.warn).not.toHaveBeenCalled();
  });
});
