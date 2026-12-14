/**
 * Shared setup of the CliManager suites: vscode, settings, node fs and the pure planner/runner are mocked so only the
 * manager's decisions are under test. Suites import this first, so the mocks are registered ahead of the manager.
 */
import { vi } from 'vitest';

const h = vi.hoisted(() => ({
  trusted: false,
  grant: undefined as undefined | (() => void),
  info: vi.fn(),
  warn: vi.fn(),
  exec: vi.fn(),
  hash: 'aaaaaaaaaaaaaaaa',
  built: new Set<string>(),
  /** What launching the scanner with `--version` yields. */
  launch: vi.fn(),
  /** What the release download yields. */
  download: vi.fn(),
  cancel: undefined as undefined | (() => void),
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
    withProgress: (_o: unknown, task: (p: unknown, t: unknown) => unknown) =>
      task({ report: () => undefined }, { isCancellationRequested: false, onCancellationRequested: (l: () => void) => { h.cancel = l; } }),
  },
  ProgressLocation: { Notification: 15 },
  commands: { executeCommand: (...a: unknown[]) => h.exec(...a) },
  // Mirrors vscode.l10n.t without a bundle: the English source with {n} placeholders filled.
  l10n: { t: (s: string, ...a: unknown[]) => s.replace(/\{(\d+)\}/g, (_m, i: string) => String(a[Number(i)])) },
}));
vi.mock('../../core/vscode-settings', () => ({ getSetting: <T>(_k: string, d: T): T => d }));
vi.mock('../../cli/cli-node', () => ({
  nodeDiscoveryFs: () => ({ isFile: async (p: string) => h.built.has(p), listDir: async () => [], which: async () => undefined }),
  nodeBuildFs: () => ({}), nodeBuildIo: () => ({}), // execStreaming takes one options object; tests assert on positional (exe, args, cwd, onLine, isCancelled), so adapt here.
  execStreaming: (o: { exe: string; args: string[]; cwd: string; onLine: unknown; isCancelled: unknown }) => h.launch(o.exe, o.args, o.cwd, o.onLine, o.isCancelled), nodeDownloadIo: () => ({}),
}));
vi.mock('../../cli/cli-manifest', () => ({ describeAsset: () => '', manifestUrl: () => '', downloadCli: () => h.download() }));
vi.mock('../../cli/cli-build', async (orig) => {
  const real = await orig<typeof import('../../cli/cli-build')>();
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

import { runBuild } from '../../cli/cli-build';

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

/** Back to an untrusted window with nothing built, a "Set Up" answer, a launching scanner and a declined download. */
function resetHarness(): void {
  h.trusted = false; h.grant = undefined; h.hash = 'aaaaaaaaaaaaaaaa'; h.built.clear(); h.planArgs.length = 0;
  h.info.mockReset(); h.warn.mockReset(); h.exec.mockReset(); vi.mocked(runBuild).mockClear();
  answer('Set Up');
  h.launch.mockReset(); h.launch.mockResolvedValue({ code: 0, output: 'saropa_scan 0.1.0\n' });
  h.download.mockReset(); h.download.mockResolvedValue({ ok: false, reason: 'declined', message: 'declined' });
}

export { answer, h, makeCtx, prompts, resetHarness };
