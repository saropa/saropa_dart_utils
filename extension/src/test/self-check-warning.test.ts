/** Startup self-check: the single warning, its buttons and when it is held back. */
import { afterAll, beforeEach, describe, expect, it } from 'vitest';
// First, so its vscode mock is registered ahead of the modules under test.
import { broken, h, lastChance, removeFolders, resetHarness, settle, setup } from './helpers/self-check-harness';
import { startSelfCheck } from '../cli/self-check-startup';
import { SELF_CHECK_KEY } from '../core/self-check-memory';
import { ScanCancelledError } from '../core/types';

beforeEach(resetHarness);
afterAll(removeFolders);

describe('startup self-check warning', () => {
  for (const [pick, command] of [['Show Log', 'saropaUtils.showRunLog'], ['Set Up', 'saropaUtils.setupScanner']]) {
    it(`"${pick}" runs ${command}`, async () => {
      h.pick = pick;
      startSelfCheck(setup(async () => 'garbage', { state: lastChance() }).host); await settle();
      expect(h.exec).toHaveBeenCalledWith(command);
    });
  }
  it('"Copy Diagnostics" passes the warning and the underlying failure to the copy command', async () => {
    h.pick = 'Copy Diagnostics';
    startSelfCheck(setup(broken, { state: lastChance() }).host); await settle();
    expect(h.exec).toHaveBeenCalledWith('saropaUtils.copyScannerDiagnostics', { warning: expect.stringContaining('cannot run'), failure: 'spawn dart EBUSY' });
  });
  for (const cause of ['Could not find package "saropa_scan" or file "saropa_scan"', 'spawn C:\\Program Files\\dart\\bin\\dart.exe ENOENT']) {
    it(`does not repeat a setup warning that explains the failure: ${cause}`, async () => {
      const state = lastChance();
      startSelfCheck(setup(async () => { throw new Error(cause); }, { state, warned: true }).host); await settle();
      expect(h.warn).not.toHaveBeenCalled();
      expect(state[SELF_CHECK_KEY]).toBe('2.1.2');
    });
  }
  it('still warns after a setup warning when the failure has another cause', async () => {
    startSelfCheck(setup(async () => { throw new Error('spawn /x/saropa_scan EACCES'); }, { state: lastChance(), warned: true }).host); await settle();
    expect(h.warn).toHaveBeenCalledTimes(1);
  });
  it('blames the project, not the machine, when doctor fails but --version answers', async () => {
    const s = setup(async () => { throw new Error('Error: While parsing a flow sequence'); }, { probe: async () => 'saropa_scan 0.3.0\n' });
    startSelfCheck(s.host); await settle();
    expect(h.warn).not.toHaveBeenCalled();
    expect(s.logs[0]).toContain('saropa_scan 0.3.0 runs');
    expect(s.logs[0]).toContain('flow sequence');
    expect(s.state[SELF_CHECK_KEY]).toBe('2.1.2');
  });
  it('leaves the question open when the --version probe is cancelled', async () => {
    const s = setup(async () => 'garbage', { probe: async () => { throw new ScanCancelledError(); } });
    startSelfCheck(s.host); await settle();
    expect(h.warn).not.toHaveBeenCalled();
    expect(s.state[SELF_CHECK_KEY]).toBeUndefined();
  });
});
