import { describe, expect, it } from 'vitest';
import { DiscoveryDeps, assetKey, discoverCli, joinLike } from '../cli/cli-discovery';
import { CliAsset, DownloadDeps, downloadCli, isAllowedDownloadUrl, manifestUrl, parseManifest } from '../cli/cli-manifest';
import { MAX_BUSY_ATTEMPTS, backoffDelayMs, cliCompatible, machineBusy, parseCapabilities, politeArgs, rangeFromScannerVersion, retryWhileBusy } from '../cli/policy';
import { SaveScanGate } from '../scan/save-gate';
import { DEFAULTS } from '../core/settings';
import { FindingStore } from '../core/store';
import { Finding, ScannerClient } from '../core/types';
import { ScanService } from '../scan/scan-service';
import { isSafeGitRef, buildScanArgs, buildFixArgs } from '../core/cli';
import { sanitizeSettings } from '../core/settings';
import { readWithLegacy, userLevelOnly } from '../core/legacy-settings';
import { buildSections, DEFAULT_GROUP } from '../diagnostics/group-by';
import { buildReport, DEFAULT_FILTER } from '../report/report-model';
import { parseProgressLine } from '../progress/progress-events';
import { beginState, describeProgress, reduceProgress } from '../progress/progress-state';

const files = (present: string[], extra: Partial<DiscoveryDeps> = {}): DiscoveryDeps => ({
  platform: 'linux', arch: 'x64', extensionPath: '/ext', storagePath: '/store', settingPath: '', downloadDeclined: false, legacyCommand: 'dart run saropa_scan:saropa_scan',
  isFile: async (p) => present.includes(p), listDir: async (p) => (p === '/store/cli' ? ['0.1.0', '0.2.0', '0.10.0'] : []),
  which: async () => undefined, ...extra,
});

describe('CLI discovery order', () => {
  it('setting beats everything, even when wrong (with a warning)', async () => {
    expect(await discoverCli(files(['/ext/bin/linux-x64/saropa_scan', '/my/scan'], { settingPath: '/my/scan' }))).toMatchObject({ source: 'setting', exe: '/my/scan' });
    expect((await discoverCli(files([], { settingPath: '/nope' }))).warning).toContain('/nope');
  });
  it('bundled > PATH > cached (newest) > download > dart run', async () => {
    const which = async (): Promise<string> => '/usr/bin/saropa_scan';
    expect(await discoverCli(files(['/ext/bin/linux-x64/saropa_scan'], { which }))).toMatchObject({ source: 'bundled' });
    expect(await discoverCli(files([], { which }))).toMatchObject({ source: 'path', exe: '/usr/bin/saropa_scan' });
    expect(await discoverCli(files(['/store/cli/0.2.0/saropa_scan', '/store/cli/0.10.0/saropa_scan']))).toMatchObject({ source: 'cached', exe: '/store/cli/0.10.0/saropa_scan' });
    expect(await discoverCli(files([]))).toMatchObject({ source: 'download' });
    const last = await discoverCli(files([], { downloadDeclined: true }));
    expect(last).toMatchObject({ source: 'dart-run', exe: 'dart', args: ['run', 'saropa_scan:saropa_scan'] }); expect(last.warning).toBeTruthy();
  });
  // Guards joinLike: a backslash (Windows) base must keep backslashes on every host, independent of the host OS path module.
  it('joins paths in the base path separator style', async () => {
    const win = 'C:\\ext\\bin\\win32-x64\\saropa_scan.exe';
    expect(await discoverCli(files([win], { platform: 'win32', extensionPath: 'C:\\ext' }))).toMatchObject({ source: 'bundled', exe: win });
    expect(await discoverCli(files(['/ext/bin/linux-x64/saropa_scan'], { extensionPath: '/ext/' }))).toMatchObject({ source: 'bundled', exe: '/ext/bin/linux-x64/saropa_scan' });
  });
  // Heuristic guards for joinLike: separator style comes from the base string only, never the host OS.
  it('keeps a posix base with a literal backslash posix', () => {
    expect(joinLike('/ext\\odd', 'bin', 'x')).toBe('/ext\\odd/bin/x');
  });
  it('keeps forward slashes for a drive-letter base without backslashes', () => {
    expect(joinLike('C:/ext', 'bin', 'x.exe')).toBe('C:/ext/bin/x.exe');
    expect(joinLike('C:\\ext', 'bin', 'x.exe')).toBe('C:\\ext\\bin\\x.exe');
  });
  it('joins UNC bases with backslashes', () => {
    expect(joinLike('\\\\srv\\share', 'cli', 'x.exe')).toBe('\\\\srv\\share\\cli\\x.exe');
  });
  it('ignores empty parts and normalizes trailing separators', () => {
    expect(joinLike('/ext', '', 'bin', '', 'x')).toBe('/ext/bin/x');
    expect(joinLike('/ext/', 'bin')).toBe('/ext/bin');
    expect(joinLike('C:\\ext\\', 'bin')).toBe('C:\\ext\\bin');
    expect(joinLike('', 'bin', 'x')).toBe('bin/x');
  });
  it('windows names and asset keys', async () => {
    expect(await discoverCli(files(['/ext/bin/win32-x64/saropa_scan.exe'], { platform: 'win32' }))).toMatchObject({ source: 'bundled' });
    expect(assetKey('darwin', 'arm64')).toBe('macos-arm64'); expect(assetKey('win32', 'x64')).toBe('windows-x64'); expect(assetKey('linux', 'x64')).toBe('linux-x64');
  });
});

const SHA = 'a'.repeat(64);
const manifest = JSON.stringify({ version: '0.1.0', tag: 'scanner-v0.1.0', assets: {
  'linux-x64': { file: 'saropa_scan-0.1.0-linux-x64', url: 'https://github.com/saropa/saropa_dart_utils/releases/download/scanner-v0.1.0/saropa_scan-0.1.0-linux-x64', sha256: SHA, size: 1048576 },
  'macos-arm64': { file: 'x', url: 'http://insecure.example.com/x', sha256: SHA, size: 1 },
  'windows-x64': { file: 'x', url: 'https://github.com/x', sha256: 'short', size: 1 } } });

describe('manifest and download verification', () => {
  it('parses valid assets and drops unsafe ones', () => {
    const m = parseManifest(manifest);
    expect(m?.assets.map((a) => a.platform)).toEqual(['linux-x64']);
    expect(parseManifest('{"version":1}')).toBeUndefined(); expect(parseManifest('nope')).toBeUndefined();
    expect(isAllowedDownloadUrl('https://user:pw@github.com/x')).toBe(false);
    expect(isAllowedDownloadUrl('https://127.0.0.1/x')).toBe(false); expect(isAllowedDownloadUrl('https://localhost/x')).toBe(false);
    expect(manifestUrl('0.1.0')).toContain('scanner-v0.1.0/saropa_scan-manifest.json');
  });
  const mk = (hash: string, accept = true, log: string[] = []): DownloadDeps => ({
    fetchText: async () => manifest, fetchToFile: async (_u, d) => { log.push(`get ${d}`); }, sha256File: async () => hash,
    confirm: async (a: CliAsset) => { log.push(`confirm ${a.sha256.slice(0, 4)}`); return accept; },
    install: async (t) => { log.push(`install ${t}`); return '/store/cli/0.1.0/saropa_scan'; }, remove: async (p) => { log.push(`rm ${p}`); }, tmpPath: () => '/tmp/dl',
  });
  it('installs only after the SHA-256 matches', async () => {
    const log: string[] = [];
    expect(await downloadCli(mk(SHA.toUpperCase(), true, log), 'linux-x64', 'u')).toEqual({ ok: true, exe: '/store/cli/0.1.0/saropa_scan', version: '0.1.0' });
    expect(log).toEqual(['confirm aaaa', 'get /tmp/dl', 'install /tmp/dl']);
  });
  it('mismatch deletes the file and never installs', async () => {
    const log: string[] = [];
    expect(await downloadCli(mk('b'.repeat(64), true, log), 'linux-x64', 'u')).toMatchObject({ ok: false, reason: 'hash-mismatch' });
    expect(log).toEqual(['confirm aaaa', 'get /tmp/dl', 'rm /tmp/dl']);
  });
  it('declined downloads nothing; missing platform is reported', async () => {
    const log: string[] = [];
    expect(await downloadCli(mk(SHA, false, log), 'linux-x64', 'u')).toMatchObject({ reason: 'declined' });
    expect(log).toEqual(['confirm aaaa']);
    expect(await downloadCli(mk(SHA), 'linux-arm64', 'u')).toMatchObject({ reason: 'no-asset' });
  });
});

describe('backoff, busy machine, capabilities', () => {
  it('backoff grows, is capped, never zero', () => {
    const d = [0, 1, 2, 3, 4, 10].map((n) => backoffDelayMs(n, () => 0));
    expect(d).toEqual([2000, 4000, 8000, 16000, 30000, 30000]);
    expect(backoffDelayMs(0, () => 1)).toBe(2500);
  });
  it('exit 75 retries with backoff, then succeeds; cancel stops; gives up eventually', async () => {
    const waits: number[] = []; let n = 0;
    const r = await retryWhileBusy({ attempt: async () => ({ code: ++n < 3 ? 75 : 0, value: n }), sleep: async () => undefined, cancelled: () => false, onWait: (_a, ms) => waits.push(ms), random: () => 0 });
    expect(r).toMatchObject({ code: 0, value: 3, gaveUp: false }); expect(waits).toEqual([2000, 4000]);
    let cancelled = false; let calls = 0;
    const c = await retryWhileBusy({ attempt: async () => ({ code: 75, value: ++calls }), sleep: async () => { cancelled = true; }, cancelled: () => cancelled, onWait: () => undefined });
    expect(calls).toBe(1); expect(c.code).toBe(75);
    let k = 0;
    const g = await retryWhileBusy({ attempt: async () => ({ code: 75, value: ++k }), sleep: async () => undefined, cancelled: () => false, onWait: () => undefined });
    expect(g.gaveUp).toBe(true); expect(k).toBe(MAX_BUSY_ATTEMPTS + 1);
  });
  it('busy-machine decision', () => {
    const s = { load1: 1, cores: 4, freeBytes: 4e9, minFreeMb: 256, lintsActive: false, polite: true };
    expect(machineBusy(s)).toEqual({ busy: false });
    expect(machineBusy({ ...s, load1: 3 })).toMatchObject({ busy: true });
    expect(machineBusy({ ...s, load1: 2.5, lintsActive: true })).toMatchObject({ busy: true, reason: expect.stringContaining('Saropa Lints') });
    expect(machineBusy({ ...s, load1: 2.5 })).toEqual({ busy: false });
    expect(machineBusy({ ...s, freeBytes: 1e6 })).toMatchObject({ busy: true });
    expect(machineBusy({ ...s, load1: 99, polite: false })).toEqual({ busy: false });
    expect(machineBusy({ ...s, load1: 0, freeBytes: 1, minFreeMb: 0 })).toEqual({ busy: false });
  });
  it('probes flags once and omits unknown ones', () => {
    const help = '    --priority   low|normal\n    --lock       fail|wait|attach\n-j, --jobs   Parallel (auto, N)\n';
    const c = parseCapabilities(help);
    expect(c).toMatchObject({ priority: true, lock: true, jobsAuto: true, maxMemory: false });
    expect(politeArgs(c, true, 0)).toEqual(['--priority', 'low', '--jobs', 'auto', '--lock', 'wait']);
    expect(politeArgs(c, true, 4)).toEqual(['--priority', 'low', '--lock', 'wait']);
    expect(politeArgs(parseCapabilities('--jobs  Parallel isolates (default: cores - 1)'), true, 0)).toEqual([]);
    expect(politeArgs(c, false, 0)).toEqual([]);
  });
  it('derives and applies the scanner version range', () => {
    expect(rangeFromScannerVersion('0.1.0')).toBe('>=0.1.0 <0.2.0'); expect(rangeFromScannerVersion('1.4.2')).toBe('>=1.4.2 <2.0.0'); expect(rangeFromScannerVersion('x')).toBeUndefined();
    expect(cliCompatible('0.1.5', '>=0.1.0 <0.2.0')).toBe(true); expect(cliCompatible('0.2.0', '>=0.1.0 <0.2.0')).toBe(false); expect(cliCompatible(undefined, '>=0.1.0 <0.2.0')).toBe(true);
  });
  it('reads lock and throttle events into a note', () => {
    const e = parseProgressLine('{"event":"lock","state":"waiting"}');
    expect(e).toMatchObject({ event: 'lock', state: 'waiting' });
    const s = reduceProgress(beginState('scan'), e!);
    expect(describeProgress(s)).toContain('Another scan is already running');
    expect(reduceProgress(s, { event: 'progress', phase: 'scan', done: 1, total: 2 }).note).toBeUndefined();
    expect(reduceProgress(beginState('scan'), parseProgressLine('{"event":"throttle","message":"slowing down"}')!).note).toBe('slowing down');
  });
});

describe('save gate (busy machine) and one-scan queue', () => {
  it('runs immediately when idle; waits and hints while busy; drains in order', async () => {
    let busy = true; const ran: string[] = []; const hints: (string | undefined)[] = []; let tick: (() => void) | undefined;
    const g = new SaveScanGate({ verdict: () => (busy ? { busy: true, reason: 'x' } : { busy: false }), run: async (f) => { ran.push(f); }, hint: (t) => hints.push(t),
      setTimer: (fn) => { tick = fn; return 1; }, clearTimer: () => undefined });
    g.request('a.dart'); g.request('b.dart'); g.request('a.dart');
    expect(ran).toEqual([]); expect(g.waiting).toEqual(['b.dart', 'a.dart']); expect(hints[0]).toContain('waiting for the machine to settle');
    tick?.(); await Promise.resolve(); expect(ran).toEqual([]);
    busy = false; tick?.(); await new Promise((r) => setTimeout(r, 5));
    expect(ran).toEqual(['b.dart', 'a.dart']); expect(hints[hints.length - 1]).toBeUndefined();
    g.request('c.dart'); expect(ran).toContain('c.dart');
  });
  const mkSvc = (log: string[], hold: Record<string, () => void>): ScanService => {
    const res = (name: string) => async (o: { file?: string }, t: { onCancel(cb: () => void): void }) => {
      const id = `${name}:${o.file ?? '*'}`; log.push(`start ${id}`);
      await new Promise<void>((resolve) => { hold[id] = resolve; t.onCancel(resolve); });
      log.push(`end ${id}`); return { findings: [] as Finding[], exitCode: 0, stderr: '' };
    };
    const client = { scan: res('scan'), dupes: res('dupes'), fix: async () => ({ exitCode: 0, stdout: '', stderr: '' }), refreshCatalog: async () => '', excludeList: async () => [], excludeAdd: async () => undefined,
      excludeRemove: async () => undefined, doctor: async () => '{}', explain: async () => '' } as unknown as ScannerClient;
    return new ScanService({ client, store: new FindingStore(), root: () => '/w', settings: () => DEFAULTS, excludes: () => [], log: () => undefined });
  };
  it('explicit runs queue (never two at once); a running save scan yields', async () => {
    const log: string[] = []; const hold: Record<string, () => void> = {}; const s = mkSvc(log, hold);
    const a = s.run('scan', undefined, { queue: true }); const b = s.run('dupes', undefined, { queue: true });
    await new Promise((r) => setTimeout(r, 5));
    expect(log).toEqual(['start scan:*']); expect(s.workspaceBusy).toBe(true);
    hold['scan:*'](); await a; await new Promise((r) => setTimeout(r, 5));
    expect(log).toEqual(['start scan:*', 'end scan:*', 'start dupes:*']);
    hold['dupes:*'](); await b;
    const save = s.run('scan', 'a.dart'); await new Promise((r) => setTimeout(r, 5));
    const explicit = s.run('scan', undefined, { queue: true }); await new Promise((r) => setTimeout(r, 5));
    expect(log.slice(-3)).toEqual(['start scan:a.dart', 'end scan:a.dart', 'start scan:*']);
    hold['scan:*'](); await explicit; await save;
  });
  it('cancel drops queued runs', async () => {
    const log: string[] = []; const hold: Record<string, () => void> = {}; const s = mkSvc(log, hold);
    const a = s.run('scan', undefined, { queue: true }); const b = s.run('dupes', undefined, { queue: true });
    await new Promise((r) => setTimeout(r, 5)); s.cancel(); await a; await b;
    expect(log.filter((l) => l.startsWith('start'))).toEqual(['start scan:*']); expect(s.workspaceBusy).toBe(false);
  });
});

describe('argument safety (changedSince etc.)', () => {
  it('git refs', () => {
    for (const ok of ['HEAD~1', 'origin/main', 'v1.2.3', '@{upstream}', 'main^', 'a..b']) { expect(isSafeGitRef(ok)).toBe(true); }
    for (const bad of ['--output=/etc/passwd', '-p', '', 'a b', 'a;b', '$(x)', 'a\nb', 'x'.repeat(201)]) { expect(isSafeGitRef(bad)).toBe(false); }
  });
  it('sanitised away and never passed unsafely', () => {
    expect(sanitizeSettings({ changedSince: '--output=x' }).changedSince).toBe('');
    expect(sanitizeSettings({ changedSince: ' HEAD~2 ' }).changedSince).toBe('HEAD~2');
    expect(buildScanArgs({ workspaceRoot: '/w', minConfidence: 0.5, exclude: [], changedSince: '--output=x' }).join(' ')).not.toContain('changed-since');
    expect(buildScanArgs({ workspaceRoot: '/w', minConfidence: 0.5, exclude: [], changedSince: 'HEAD~1' })).toContain('--changed-since=HEAD~1');
    expect(buildScanArgs({ workspaceRoot: '/w', minConfidence: 0.5, exclude: ['-x'] })).toContain('--exclude=-x');
    expect(buildFixArgs({ workspaceRoot: '/w', file: '-evil.dart', minConfidence: 0, exclude: [], safety: 'safe' })[1]).toBe('./-evil.dart');
  });
  it('machine-only keys ignore workspace values, legacy keys fall back', () => {
    expect(userLevelOnly({ workspaceValue: '--x', globalValue: 'main' })).toEqual({ globalValue: 'main' });
    expect(readWithLegacy(userLevelOnly({ workspaceValue: 'w' }), userLevelOnly({ workspaceValue: 'old-ws' }), 'dflt')).toBe('dflt');
    expect(readWithLegacy({}, { globalValue: 0.9 }, 0.7)).toBe(0.9);
    expect(readWithLegacy({ workspaceValue: 0.5 }, { globalValue: 0.9 }, 0.7)).toBe(0.5);
    expect(readWithLegacy(undefined, undefined, 0.7)).toBe(0.7);
  });
});

describe('two peer sections', () => {
  const R = { startLine: 1, startCol: 1, endLine: 1, endCol: 2 };
  const f = (o: Partial<Finding>): Finding => ({ kind: 'replaceable', ruleId: 'string.nullIfEmpty', file: 'a.dart', range: R, severity: 'info', message: 'm', ...o });
  const all = [f({}), f({ file: 'b.dart' }), f({ ruleId: 'num.isBetween' }), f({ kind: 'duplicate', ruleId: 'clone.duplicate', hash: 'H1', file: 'c.dart' }), f({ kind: 'duplicate', ruleId: 'clone.duplicate', hash: 'H1', file: 'd.dart' })];
  it('utils first by member, repeated second by cluster, same shape', () => {
    expect(DEFAULT_GROUP).toBe('util');
    const [u, r] = buildSections(all, 'util');
    expect(u).toMatchObject({ id: 'utils', count: 3 }); expect(u.groups.map((g) => [g.label, g.items.length])).toEqual([['nullIfEmpty', 2], ['isBetween', 1]]);
    expect(r).toMatchObject({ id: 'repeated', count: 1 }); expect(r.groups[0].label).toBe('Cluster H1');
  });
  it('the group-by toggle applies to both', () => {
    const [u, r] = buildSections(all, 'folder');
    expect(u.groups.map((g) => g.label)).toEqual(['.']); expect(r.groups.map((g) => g.label)).toEqual(['.']);
    expect(buildSections([all[0]], 'util')).toHaveLength(1);
    expect(buildSections([], 'util')).toEqual([]);
  });
  it('report headline numbers', () => {
    const m = buildReport(all, DEFAULT_FILTER, [], []);
    expect(m.summary).toMatchObject({ opportunities: 3, clusters: 1 });
    expect(m.byUtil).toEqual([{ key: 'nullIfEmpty', count: 2 }, { key: 'isBetween', count: 1 }]);
  });
});
