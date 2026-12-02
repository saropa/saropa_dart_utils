import { describe, expect, it } from 'vitest';
import { BuildIo, BuildProbeDeps, builtExePath, findScannerSource, parseScannerPubspec, planBuild, runBuild } from '../cli/cli-build';
import { DiscoveryDeps, discoverCli } from '../cli/cli-discovery';

const PUBSPEC = 'name: saropa_scan\nversion: 0.1.0\n';

/** Probe deps over an in-memory file map; `which` answers only for names in `onPath`. */
const probe = (fs: Record<string, string>, extra: Partial<BuildProbeDeps> = {}, onPath: Record<string, string> = { dart: '/usr/bin/dart' }): BuildProbeDeps => ({
  platform: 'linux', extensionPath: '/ext', storagePath: '/store', workspaceRoots: ['/ws'],
  isFile: async (p) => p in fs, exists: async (p) => p in fs, readText: async (p) => fs[p], which: async (n) => onPath[n], ...extra,
});
const wsSource = { '/ws/tool/scanner/pubspec.yaml': PUBSPEC, '/ws/tool/scanner/bin/saropa_scan.dart': '' };

describe('scanner source lookup', () => {
  it('accepts only a saropa_scan pubspec with a safe version', () => {
    expect(parseScannerPubspec(PUBSPEC)).toBe('0.1.0');
    expect(parseScannerPubspec('name: other\nversion: 0.1.0\n')).toBeUndefined();
    expect(parseScannerPubspec('name: saropa_scan\nversion: ../../x\n')).toBeUndefined();
    expect(parseScannerPubspec('name: saropa_scan\n')).toBeUndefined();
  });
  it('prefers source bundled in the extension over the workspace copy', async () => {
    const fs = { ...wsSource, '/ext/scanner-src/pubspec.yaml': 'name: saropa_scan\nversion: 0.2.0\n', '/ext/scanner-src/bin/saropa_scan.dart': '' };
    expect(await findScannerSource(probe(fs))).toEqual({ dir: '/ext/scanner-src', version: '0.2.0' });
    expect(await findScannerSource(probe(wsSource))).toEqual({ dir: '/ws/tool/scanner', version: '0.1.0' });
  });
  it('requires the entry point, not just the pubspec', async () => {
    expect(await findScannerSource(probe({ '/ws/tool/scanner/pubspec.yaml': PUBSPEC }))).toBeUndefined();
  });
});

describe('build plan', () => {
  it('plans a versioned output with a partial dir', async () => {
    const p = await planBuild(probe(wsSource));
    expect(p).toMatchObject({ ok: true, dart: '/usr/bin/dart', out: '/store/cli/built-0.1.0/saropa_scan', partialDir: '/store/cli/built-0.1.0.partial' });
    expect(builtExePath('C:\\st', '0.1.0', 'win32')).toBe('C:\\st\\cli\\built-0.1.0\\saropa_scan.exe');
  });
  it('lists every blocker so the message names exactly what is missing', async () => {
    expect(await planBuild(probe(wsSource, {}, {}))).toMatchObject({ ok: false, blockers: ['no-dart'] });
    expect(await planBuild(probe({}, { storagePath: undefined }, {}))).toMatchObject({ ok: false, blockers: ['no-dart', 'no-source', 'no-storage'] });
  });
  it('finds dart.exe on Windows and treats the bare fallback name as missing', async () => {
    const win = { ...wsSource };
    expect(await planBuild(probe(win, { platform: 'win32' }, { 'dart.exe': 'C:\\dart\\dart.exe' }))).toMatchObject({ ok: true, dart: 'C:\\dart\\dart.exe' });
    expect(await planBuild(probe(win, { platform: 'win32' }, {}))).toMatchObject({ ok: false, blockers: ['no-dart'] });
  });
});

/** Recording BuildIo: exit codes are scripted per step; `cancelAfter` flips cancellation once that step has run. */
function io(codes: number[], cancelAfter?: number): { io: BuildIo; calls: string[] } {
  const calls: string[] = []; let n = 0; let cancelled = false;
  return { calls, io: {
    exec: async (exe, args, cwd) => { calls.push(`exec ${args.join(' ')} @${cwd}`); const code = codes[n] ?? 0; n++; if (cancelAfter === n) { cancelled = true; } return { code, output: code ? 'line1\nboom' : 'ok' }; },
    cancelled: () => cancelled, mkdir: async (p) => { calls.push(`mkdir ${p}`); }, removeDir: async (p) => { calls.push(`rm ${p}`); },
    rename: async (a, b) => { calls.push(`mv ${a} ${b}`); }, step: (s) => { calls.push(`step ${s}`); },
  } };
}

describe('runBuild', () => {
  it('pub get, compile into the partial dir, then moves it into place', async () => {
    const plan = await planBuild(probe(wsSource));
    if (!plan.ok) { throw new Error('expected a plan'); }
    const h = io([0, 0]);
    expect(await runBuild(plan, h.io)).toEqual({ ok: true, exe: '/store/cli/built-0.1.0/saropa_scan', version: '0.1.0' });
    expect(h.calls).toContain('exec pub get @/ws/tool/scanner');
    expect(h.calls).toContain('exec compile exe bin/saropa_scan.dart -o /store/cli/built-0.1.0.partial/saropa_scan @/ws/tool/scanner');
    expect(h.calls[h.calls.length - 1]).toBe('mv /store/cli/built-0.1.0.partial /store/cli/built-0.1.0');
  });
  it('reports the failing step with the output tail and never installs', async () => {
    const plan = await planBuild(probe(wsSource));
    if (!plan.ok) { throw new Error('expected a plan'); }
    const h = io([1]);
    expect(await runBuild(plan, h.io)).toEqual({ ok: false, reason: 'pub-get-failed', detail: 'line1\nboom' });
    expect(h.calls.some((c) => c.startsWith('mv'))).toBe(false);
    expect(await runBuild(plan, io([0, 3]).io)).toMatchObject({ ok: false, reason: 'compile-failed' });
  });
  it('stops on cancel', async () => {
    const plan = await planBuild(probe(wsSource));
    if (!plan.ok) { throw new Error('expected a plan'); }
    expect(await runBuild(plan, io([0, 0], 1).io)).toMatchObject({ ok: false, reason: 'cancelled' });
  });
});

const disc = (present: string[], extra: Partial<DiscoveryDeps> = {}): DiscoveryDeps => ({
  platform: 'linux', arch: 'x64', extensionPath: '/ext', storagePath: '/store', settingPath: '', downloadDeclined: false, legacyCommand: 'dart run saropa_scan:saropa_scan',
  isFile: async (p) => present.includes(p), listDir: async () => ['built-0.0.9'], which: async () => undefined, ...extra,
});

describe('discovery with the build step', () => {
  const built = '/store/cli/built-0.1.0/saropa_scan';
  it('uses the build of the current source version, never a stale one as `cached`', async () => {
    expect(await discoverCli(disc([built], { builtPath: built, buildAvailable: true }))).toMatchObject({ source: 'built', exe: built });
    expect(await discoverCli(disc(['/store/cli/built-0.0.9/saropa_scan'], { builtPath: built, buildAvailable: true }))).toMatchObject({ source: 'build' });
  });
  it('build comes before download; declined build goes to download', async () => {
    expect(await discoverCli(disc([], { buildAvailable: true }))).toMatchObject({ source: 'build' });
    expect(await discoverCli(disc([], { buildAvailable: true, buildDeclined: true }))).toMatchObject({ source: 'download' });
  });
  it('the dart-run fallback names what blocks setup', async () => {
    const r = await discoverCli(disc([], { downloadDeclined: true, buildBlocker: 'Dart SDK not found on PATH' }));
    expect(r.source).toBe('dart-run'); expect(r.warning).toContain('Dart SDK not found on PATH');
  });
});
