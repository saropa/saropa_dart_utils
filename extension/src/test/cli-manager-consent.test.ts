/** Build consent is stored per source hash, so changed source is asked about again. */
import { beforeEach, describe, expect, it } from 'vitest';
// First, so its mocks are registered ahead of the modules under test.
import { answer, h, makeCtx, prompts, resetHarness } from './helpers/cli-manager-harness';
import { runBuild } from '../cli/cli-build';
import { CliManager } from '../cli/cli-manager';

beforeEach(resetHarness);

describe('CliManager consent per source hash (security #5)', () => {
  it('the prompt says the scanner is compiled from source shipped with the extension', async () => {
    h.trusted = true;
    await new CliManager(makeCtx().ctx, () => undefined).resolve();
    const [msg, opts] = h.info.mock.calls[0] as [string, { detail: string }];
    expect(msg).toContain('shipped with the extension');
    expect(opts.detail).toContain('shipped with this extension');
    expect(opts.detail).toContain(h.hash);
  });
  it('stores consent as the hash and does not ask again for the same hash', async () => {
    h.trusted = true;
    const { ctx, state } = makeCtx({ 'saropaUtils.cli.buildConsentHash': h.hash });
    expect((await new CliManager(ctx, () => undefined).resolve()).source).toBe('built');
    expect(prompts()).toBe(0);
    expect(state['saropaUtils.cli.buildConsentHash']).toBe(h.hash);
  });
  it('asks again when the bundled source hash changed, and ignores the old boolean flag', async () => {
    h.trusted = true; h.hash = 'bbbbbbbbbbbbbbbb';
    const { ctx, state } = makeCtx({ 'saropaUtils.cli.buildConsentHash': 'aaaaaaaaaaaaaaaa', 'saropaUtils.cli.buildConsent': true });
    await new CliManager(ctx, () => undefined).resolve();
    expect(prompts()).toBe(1);
    expect(state['saropaUtils.cli.buildConsentHash']).toBe('bbbbbbbbbbbbbbbb');
  });
  it('a decline is remembered for that hash only', async () => {
    h.trusted = true; answer(undefined);
    const { ctx, state } = makeCtx({ 'saropaUtils.cli.downloadDeclined': true });
    await new CliManager(ctx, () => undefined).resolve();
    expect(state['saropaUtils.cli.buildDeclinedHash']).toBe(h.hash);
    expect(runBuild).not.toHaveBeenCalled();
    h.info.mockClear(); answer('Set Up'); h.hash = 'cccccccccccccccc';
    await new CliManager(ctx, () => undefined).resolve();
    expect(prompts()).toBe(1);
    expect(runBuild).toHaveBeenCalledTimes(1);
  });
  it('Set Up Scanner builds without a prompt and rebuilds only when the hash differs', async () => {
    h.trusted = true;
    const { ctx, state } = makeCtx();
    const m = new CliManager(ctx, () => undefined);
    await m.setup();
    expect(prompts()).toBe(0);
    expect(state['saropaUtils.cli.buildConsentHash']).toBe(h.hash);
    await m.setup();
    expect(runBuild).toHaveBeenCalledTimes(1);
    h.hash = 'dddddddddddddddd';
    await m.setup();
    expect(runBuild).toHaveBeenCalledTimes(2);
  });
});
