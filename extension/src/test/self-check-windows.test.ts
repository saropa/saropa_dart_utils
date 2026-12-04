/** Startup self-check: claims between windows. */
import * as fs from 'node:fs';
import * as path from 'node:path';
import { afterAll, beforeEach, describe, expect, it } from 'vitest';
// First, so its vscode mock is registered ahead of the modules under test.
import { broken, claims, h, hang, newStorage, otherClaim, removeFolders, report, resetHarness, settle, setup } from './helpers/self-check-harness';
import { startSelfCheck } from '../cli/self-check-startup';
import { CLAIM_TTL_MS } from '../core/claim-lock';
import { FAILURES_KEY, MAX_FAILED_ATTEMPTS, RETRY_GAP_MS } from '../core/self-check-memory';

beforeEach(resetHarness);
afterAll(removeFolders);

describe('startup self-check across windows', () => {
  it('lets only one of two windows opened together probe and warn', async () => {
    const state: Record<string, unknown> = { [FAILURES_KEY]: { version: '2.1.2', count: MAX_FAILED_ATTEMPTS - 1, at: Date.now() - RETRY_GAP_MS } };
    const storage = newStorage();
    const one = setup(broken, { state, storage });
    const two = setup(broken, { state, storage });
    startSelfCheck(one.host); startSelfCheck(two.host);
    await settle(); await settle();
    expect(one.doctor.mock.calls.length + two.doctor.mock.calls.length).toBe(1);
    expect(h.warn).toHaveBeenCalledTimes(1);
    expect([...one.logs, ...two.logs]).toContain('self-check postponed: another window is checking');
    expect(claims(storage)).toEqual([]);
  });
  it('stays out while another window holds a fresh claim, and leaves that claim alone', async () => {
    const storage = newStorage();
    const file = otherClaim(storage, 0);
    const s = setup(async () => report(), { storage });
    startSelfCheck(s.host).dispose();
    startSelfCheck(s.host); await settle();
    expect(s.doctor).not.toHaveBeenCalled();
    expect(fs.readFileSync(file, 'utf8')).toBe('other');
  });
  for (const [name, age_, version] of [['expired', CLAIM_TTL_MS, '2.1.2'], ['from the future', -2 * CLAIM_TTL_MS, '2.1.2'], ['for another version', 0, '2.1.1']] as const) {
    it(`gets past a claim that is ${name}`, async () => {
      const storage = newStorage();
      otherClaim(storage, age_, version);
      const s = setup(async () => report(), { storage });
      startSelfCheck(s.host); await settle();
      expect(s.doctor).toHaveBeenCalledTimes(1);
      expect(claims(storage).filter((f) => f.includes('2.1.2'))).toEqual([]);
    });
  }
  it('gives up its claim on deactivation, before dispose returns', async () => {
    const s = setup(hang);
    const d = startSelfCheck(s.host); await settle();
    expect(claims(s.storage)).toHaveLength(1);
    d.dispose();
    expect(claims(s.storage)).toEqual([]);
  });
  it('starts no scanner call when disposed while discovery is pending', async () => {
    let go: () => void = () => undefined;
    const pending = new Promise<void>((r) => { go = r; });
    const s = setup(async () => report(), { pending: () => pending });
    const d = startSelfCheck(s.host); await settle();
    d.dispose(); go(); await settle();
    expect(s.doctor).not.toHaveBeenCalled();
    expect(claims(s.storage)).toEqual([]);
  });
  it('reports a storage folder that cannot be written instead of checking unguarded', async () => {
    const storage = path.join(newStorage(), 'file');
    fs.writeFileSync(storage, 'not a folder');
    const s = setup(async () => report(), { storage });
    startSelfCheck(s.host); await settle();
    expect(s.doctor).not.toHaveBeenCalled();
    expect(s.logs[0]).toContain('self-check failed:');
  });
});
