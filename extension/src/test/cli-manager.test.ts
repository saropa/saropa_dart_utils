/**
 * CliManager wiring for build-from-source: the Workspace Trust gate, re-resolve on trust grant, and consent stored per source hash.
 * vscode, settings, node fs and the pure planner/runner are mocked so only the manager's decisions are under test.
 */
import { beforeEach, describe, expect, it, vi } from 'vitest';

const h = vi.hoisted(() => ({
  trusted: false,
  grant: undefined as undefined | (() => void),
  info: vi.fn(),
  warn: vi.fn(),
  hash: 'aaaaaaaaaaaaaaaa',
  built: new Set<string>(),
  planArgs: [] as Array<{ trusted: boolean }>,
}));

vi.mock('vscode', () => ({
  workspace: {
    get isTrusted() { return h.trusted; },
    onDidGrantWorkspaceTrust: (l: () => void) => { h.grant = l; return { dispose: () => undefined }; },
  },
  window: {
    showInformationMessage: (...a: unknown[]) => h.info(...a),
    showWarningMessage: (...a: unknown[]) => h.warn(...a),
    withProgress: (_o: unknown, task: (p: unknown, t: unknown) => unknown) => task({ report: () => undefined }, { isCancellationRequested: false }),
  },
  ProgressLocation: { Notification: 15 },
  // Mirrors vscode.l10n.t without a bundle: the English source with {n} placeholders filled.
  l10n: { t: (s: string, ...a: unknown[]) => s.replace(/\{(\d+)\}/g, (_m, i: string) => String(a[Number(i)])) },
}));
vi.mock('../core/vscode-settings', () => ({ getSetting: <T>(_k: string, d: T): T => d }));
vi.mock('../cli/cli-node', () => ({
  nodeDiscoveryFs: () => ({ isFile: async (p: string) => h.built.has(p), listDir: async () => [], which: async () => undefined }),
  nodeBuildFs: () => ({}), nodeBuildIo: () => ({}), execStreaming: vi.fn(), nodeDownloadIo: () => ({}),
}));
vi.mock('../cli/cli-manifest', () => ({
  describeAsset: () => '', manifestUrl: () => '', downloadCli: async () => ({ ok: false, reason: 'declined', message: 'declined' }),
}));
vi.mock('../cli/cli-build', async (orig) => {
  const real = await orig<typeof import('../cli/cli-build')>();
  return {
    ...real,
    // Untrusted goes through the REAL planner (pins the gate end to end); trusted returns a fixed plan for the current hash.
    planBuild: async (d: { trusted: boolean }) => {
      h.planArgs.push({ trusted: d.trusted });
      if (!d.trusted) { return real.planBuild(d as Parameters<typeof real.planBuild>[0]); }
      const out = `/store/cli/built-${h.hash}/saropa_scan`;
      return { ok: true, dart: '/usr/bin/dart', source: { dir: '/ext/scanner-src', version: '0.1.0', hash: h.hash }, out, outDir: '', cliDir: '', workDir: '', srcCopy: '', partialDir: '', relOut: '' };
    },
    runBuild: vi.fn(async (p: { out: string }) => { h.built.add(p.out); return { ok: true, exe: p.out, version: '0.1.0' }; }),
  };
});

import { CliManager } from '../cli/cli-manager';
import { runBuild } from '../cli/cli-build';

/** In-memory globalState plus the bits of ExtensionContext the manager reads. */
function makeCtx(state: Record<string, unknown> = {}): { ctx: never; state: Record<string, unknown> } {
  const ctx = {
    subscriptions: [] as unknown[], extensionPath: '/ext', globalStorageUri: { fsPath: '/store' },
    extension: { packageJSON: { scannerVersion: '0.1.0' } },
    globalState: { get: (k: string, d?: unknown) => (k in state ? state[k] : d), update: async (k: string, v: unknown) => { state[k] = v; } },
  };
  return { ctx: ctx as never, state };
}

/** Consent prompts shown (the success toast also uses showInformationMessage, so it is filtered out). */
const prompts = (): number => h.info.mock.calls.filter((c) => String(c[0]).includes('compile from source')).length;
// "Set Up" is the consent button; anything else is a decline.
const answer = (pick: string | undefined): void => { h.info.mockImplementation(async () => pick); };

beforeEach(() => {
  h.trusted = false; h.grant = undefined; h.hash = 'aaaaaaaaaaaaaaaa'; h.built.clear(); h.planArgs.length = 0;
  h.info.mockReset(); h.warn.mockReset(); vi.mocked(runBuild).mockClear();
  answer('Set Up');
});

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
    expect(runBuild).not.toHaveBeenCalled();
  });
});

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
