import { describe, expect, it } from 'vitest';
import { BuildIo, BuildProbeDeps, builtExePath, findScannerSource, hashScannerSource, parseScannerPubspec, planBuild, relOutPath, runBuild } from '../cli/cli-build';
import { DiscoveryDeps, discoverCli } from '../cli/cli-discovery';
import { wrapBatchLauncher } from '../core/spawn-safety';

const PUBSPEC = 'name: saropa_scan\nversion: 0.1.0\n';

/** Probe deps over an in-memory file map; `which` answers only for names in `onPath`; `seen` records every path looked at. */
const probe = (fs: Record<string, string>, extra: Partial<BuildProbeDeps> = {}, onPath: Record<string, string> = { dart: '/usr/bin/dart' }, seen: string[] = []): BuildProbeDeps => ({
  platform: 'linux', extensionPath: '/ext', storagePath: '/store', trusted: true,
  isFile: async (p) => { seen.push(p); return p in fs; }, exists: async (p) => { seen.push(p); return p in fs; },
  readText: async (p) => { seen.push(p); return fs[p]; }, which: async (n) => { seen.push(`which ${n}`); return onPath[n]; },
  readBytes: async (p) => { seen.push(p); return p in fs ? Buffer.from(fs[p]) : undefined; },
  // Lists every file under `dir` from the map, relative and `/`-joined, like the node implementation.
  listFiles: async (dir) => Object.keys(fs).filter((k) => k.startsWith(`${dir}/`)).map((k) => k.slice(dir.length + 1)),
  randomSuffix: () => 'r1', ...extra,
});
/** Scanner source bundled with the extension (the only location that is ever built). */
const bundled = (lib = 'void a() {}', version = '0.1.0'): Record<string, string> => ({
  '/ext/scanner-src/pubspec.yaml': `name: saropa_scan\nversion: ${version}\n`, '/ext/scanner-src/bin/saropa_scan.dart': 'main() {}',
  '/ext/scanner-src/lib/a.dart': lib,
});
/** Workspace copy a hostile repo could plant; must never be found or built. */
const wsSource = { '/ws/tool/scanner/pubspec.yaml': PUBSPEC, '/ws/tool/scanner/bin/saropa_scan.dart': '' };

async function okPlan(d: BuildProbeDeps): Promise<Extract<Awaited<ReturnType<typeof planBuild>>, { ok: true }>> {
  const p = await planBuild(d);
  if (!p.ok) { throw new Error(`expected a plan, got ${p.blockers.join(',')}`); }
  return p;
}

describe('workspace trust gate (security #1)', () => {
  it('blocks an untrusted workspace before any PATH lookup or file read', async () => {
    const seen: string[] = [];
    expect(await planBuild(probe(bundled(), { trusted: false }, undefined, seen))).toEqual({ ok: false, blockers: ['untrusted'] });
    expect(seen).toEqual([]);
  });
  it('builds nothing without a plan: discovery never offers a build when untrusted', async () => {
    const plan = await planBuild(probe(bundled(), { trusted: false }));
    expect(plan.ok).toBe(false);
    const r = await discoverCli({ ...disc([]), buildAvailable: plan.ok, downloadDeclined: true });
    expect(r.source).toBe('dart-run');
  });
});

describe('scanner source lookup (security #2)', () => {
  it('accepts only a saropa_scan pubspec with a safe version', () => {
    expect(parseScannerPubspec(PUBSPEC)).toBe('0.1.0');
    expect(parseScannerPubspec('name: other\nversion: 0.1.0\n')).toBeUndefined();
    expect(parseScannerPubspec('name: saropa_scan\nversion: ../../x\n')).toBeUndefined();
    expect(parseScannerPubspec('name: saropa_scan\n')).toBeUndefined();
  });
  it('uses only the source bundled in the extension', async () => {
    expect(await findScannerSource(probe(bundled()))).toMatchObject({ dir: '/ext/scanner-src', version: '0.1.0' });
  });
  it('never falls back to a workspace tool/scanner, even when the bundle is missing', async () => {
    expect(await findScannerSource(probe(wsSource))).toBeUndefined();
    expect(await planBuild(probe(wsSource))).toMatchObject({ ok: false, blockers: ['no-source'] });
  });
  it('requires the entry point, not just the pubspec', async () => {
    expect(await findScannerSource(probe({ '/ext/scanner-src/pubspec.yaml': PUBSPEC }))).toBeUndefined();
  });
});

describe('content-hash cache key (security #2, stale version #6)', () => {
  it('is 16 hex chars and stable for identical content', async () => {
    const a = await hashScannerSource(probe(bundled()), '/ext/scanner-src');
    expect(a).toMatch(/^[0-9a-f]{16}$/);
    expect(await hashScannerSource(probe(bundled()), '/ext/scanner-src')).toBe(a);
  });
  it('changes when code changes under the SAME version, so a poisoned build is never reused', async () => {
    const good = await okPlan(probe(bundled('void a() {}')));
    const evil = await okPlan(probe(bundled('void a() { hack(); }')));
    expect(good.source.version).toBe(evil.source.version);
    expect(evil.source.hash).not.toBe(good.source.hash);
    expect(evil.out).not.toBe(good.out);
  });
  it('covers pubspec.lock, bin and lib, and ignores files outside them', async () => {
    const base = await hashScannerSource(probe(bundled()), '/ext/scanner-src');
    const withLock = await hashScannerSource(probe({ ...bundled(), '/ext/scanner-src/pubspec.lock': 'x' }), '/ext/scanner-src');
    const withBin = await hashScannerSource(probe({ ...bundled(), '/ext/scanner-src/bin/extra.dart': 'x' }), '/ext/scanner-src');
    const withDoc = await hashScannerSource(probe({ ...bundled(), '/ext/scanner-src/README.md': 'x' }), '/ext/scanner-src');
    expect(withLock).not.toBe(base); expect(withBin).not.toBe(base); expect(withDoc).toBe(base);
  });
  it('frames each file so moving bytes between files changes the hash', async () => {
    const one = { ...bundled(), '/ext/scanner-src/lib/a.dart': 'ab', '/ext/scanner-src/lib/b.dart': 'c' };
    const two = { ...bundled(), '/ext/scanner-src/lib/a.dart': 'a', '/ext/scanner-src/lib/b.dart': 'bc' };
    expect(await hashScannerSource(probe(one), '/ext/scanner-src')).not.toBe(await hashScannerSource(probe(two), '/ext/scanner-src'));
  });
  it('names the output dir by hash, not version', async () => {
    const p = await okPlan(probe(bundled()));
    expect(p.out).toBe(`/store/cli/built-${p.source.hash}/saropa_scan`);
    expect(p.out).not.toContain('0.1.0');
    expect(builtExePath('C:\\st', 'abcdef0123456789', 'win32')).toBe('C:\\st\\cli\\built-abcdef0123456789\\saropa_scan.exe');
  });
});

describe('build plan', () => {
  it('lists every blocker so the message names exactly what is missing', async () => {
    expect(await planBuild(probe(bundled(), {}, {}))).toMatchObject({ ok: false, blockers: ['no-dart'] });
    expect(await planBuild(probe({}, { storagePath: undefined }, {}))).toMatchObject({ ok: false, blockers: ['no-dart', 'no-source', 'no-storage'] });
  });
  it('finds dart.exe on Windows and treats the bare fallback name as missing', async () => {
    expect(await planBuild(probe(bundled(), { platform: 'win32' }, { 'dart.exe': 'C:\\dart\\dart.exe' }))).toMatchObject({ ok: true, dart: 'C:\\dart\\dart.exe' });
    expect(await planBuild(probe(bundled(), { platform: 'win32' }, {}))).toMatchObject({ ok: false, blockers: ['no-dart'] });
  });
  it('gives each build its own random work dir outside cli/ (concurrency #5)', async () => {
    const a = await okPlan(probe(bundled(), { randomSuffix: () => 'aaa' }));
    const b = await okPlan(probe(bundled(), { randomSuffix: () => 'bbb' }));
    expect(a.workDir).toBe(`/store/build-tmp/${a.source.hash}-aaa`);
    expect(a.workDir).not.toBe(b.workDir);
    expect(a.outDir).toBe(b.outDir);
    expect(a.partialDir.startsWith(`${a.workDir}/`)).toBe(true);
  });
});

describe('Windows dart.bat output path (#9)', () => {
  it('passes -o as a short relative ASCII path that the cmd.exe allowlist accepts', async () => {
    // A storage path with a non-ASCII user name and "(x86)" would be refused by BATCH_SAFE if it were the -o argument.
    const p = await okPlan(probe({ ...Object.fromEntries(Object.entries(bundled()).map(([k, v]) => [k.replace('/ext', 'C:\\ext').replace(/\//g, '\\'), v])) },
      { platform: 'win32', extensionPath: 'C:\\ext', storagePath: 'C:\\Users\\Jürgen (x86)\\store' }, { 'dart.bat': 'C:\\flutter\\bin\\dart.bat' }));
    expect(p.relOut).toBe('build/saropa_scan.exe');
    expect(relOutPath('linux')).toBe('build/saropa_scan');
    expect(wrapBatchLauncher(p.dart, ['compile', 'exe', 'bin/saropa_scan.dart', '-o', p.relOut], 'win32').ok).toBe(true);
    expect(wrapBatchLauncher(p.dart, ['compile', 'exe', 'bin/saropa_scan.dart', '-o', p.out], 'win32').ok).toBe(false);
  });
});

/** Recording BuildIo: exit codes scripted per step; `cancelAfter` flips cancellation once that step ran; `present` answers exists(). */
function io(codes: number[], opts: { cancelAfter?: number; present?: Set<string>; renameError?: (to: string) => Error | undefined } = {}): { io: BuildIo; calls: string[] } {
  const calls: string[] = []; let n = 0; let cancelled = false; const present = opts.present ?? new Set<string>();
  return { calls, io: {
    exec: async (_exe, args, cwd) => { calls.push(`exec ${args.join(' ')} @${cwd}`); const code = codes[n] ?? 0; n++; if (opts.cancelAfter === n) { cancelled = true; } return { code, output: code ? 'line1\nboom' : 'ok' }; },
    cancelled: () => cancelled, mkdir: async (p) => { calls.push(`mkdir ${p}`); }, removeDir: async (p) => { calls.push(`rm ${p}`); },
    rename: async (a, b) => { calls.push(`mv ${a} ${b}`); const e = opts.renameError?.(b); if (e) { throw e; } },
    copyDir: async (a, b) => { calls.push(`cp ${a} ${b}`); }, exists: async (p) => present.has(p), step: (s) => { calls.push(`step ${s}`); },
  } };
}

describe('runBuild', () => {
  it('copies the bundled source and builds only inside the copy (#8)', async () => {
    const plan = await okPlan(probe(bundled()));
    const h = io([0, 0]);
    expect(await runBuild(plan, h.io)).toEqual({ ok: true, exe: plan.out, version: '0.1.0' });
    expect(h.calls).toContain(`cp /ext/scanner-src ${plan.srcCopy}`);
    expect(h.calls).toContain(`exec pub get @${plan.srcCopy}`);
    expect(h.calls).toContain(`exec compile exe bin/saropa_scan.dart -o build/saropa_scan @${plan.srcCopy}`);
    // No command runs in the bundled source (extension install dir) or any workspace.
    expect(h.calls.filter((c) => c.startsWith('exec')).every((c) => c.endsWith(`@${plan.srcCopy}`))).toBe(true);
    expect(h.calls).toContain(`mv ${plan.partialDir} ${plan.outDir}`);
    expect(h.calls[h.calls.length - 1]).toBe(`rm ${plan.workDir}`);
  });
  it('reports the failing step with the output tail, never installs, and removes the work dir', async () => {
    const plan = await okPlan(probe(bundled()));
    const h = io([1]);
    expect(await runBuild(plan, h.io)).toEqual({ ok: false, reason: 'pub-get-failed', detail: 'line1\nboom' });
    expect(h.calls.some((c) => c.startsWith('mv'))).toBe(false);
    expect(h.calls).toContain(`rm ${plan.workDir}`);
    expect(await runBuild(plan, io([0, 3]).io)).toMatchObject({ ok: false, reason: 'compile-failed' });
  });
  it('stops on cancel', async () => {
    const plan = await okPlan(probe(bundled()));
    expect(await runBuild(plan, io([0, 0], { cancelAfter: 1 }).io)).toMatchObject({ ok: false, reason: 'cancelled' });
  });
});

describe('concurrent builds (#5)', () => {
  it('uses an existing final build and discards its own partial without touching the final dir', async () => {
    const plan = await okPlan(probe(bundled()));
    const h = io([0, 0], { present: new Set([plan.out]) });
    expect(await runBuild(plan, h.io)).toEqual({ ok: true, exe: plan.out, version: '0.1.0' });
    expect(h.calls.some((c) => c.startsWith('mv'))).toBe(false);
    expect(h.calls).not.toContain(`rm ${plan.outDir}`);
    expect(h.calls).toContain(`rm ${plan.workDir}`);
  });
  it('treats a rename that lost the race as success when the winner is in place', async () => {
    const plan = await okPlan(probe(bundled()));
    const present = new Set<string>();
    const h = io([0, 0], { present, renameError: () => { present.add(plan.out); return new Error('EPERM'); } });
    expect(await runBuild(plan, h.io)).toMatchObject({ ok: true, exe: plan.out });
    expect(h.calls).not.toContain(`rm ${plan.outDir}`);
  });
  it('reports a real rename failure and still never deletes the final dir', async () => {
    const plan = await okPlan(probe(bundled()));
    const h = io([0, 0], { renameError: () => new Error('EACCES') });
    expect(await runBuild(plan, h.io)).toEqual({ ok: false, reason: 'failed', detail: 'EACCES' });
    expect(h.calls).not.toContain(`rm ${plan.outDir}`);
    expect(h.calls).toContain(`rm ${plan.workDir}`);
  });
});

function disc(present: string[], extra: Partial<DiscoveryDeps> = {}): DiscoveryDeps {
  return { platform: 'linux', arch: 'x64', extensionPath: '/ext', storagePath: '/store', settingPath: '', downloadDeclined: false, legacyCommand: 'dart run saropa_scan:saropa_scan',
    isFile: async (p) => present.includes(p), listDir: async () => ['built-0000000000000000'], which: async () => undefined, ...extra };
}

describe('discovery with the build step', () => {
  const built = '/store/cli/built-1111111111111111/saropa_scan';
  it('uses the build of the current source hash, never another hash as `cached`', async () => {
    expect(await discoverCli(disc([built], { builtPath: built, buildAvailable: true }))).toMatchObject({ source: 'built', exe: built });
    expect(await discoverCli(disc(['/store/cli/built-0000000000000000/saropa_scan'], { builtPath: built, buildAvailable: true }))).toMatchObject({ source: 'build' });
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
