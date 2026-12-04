import * as fs from 'node:fs/promises';
import * as os from 'node:os';
import * as path from 'node:path';
import { describe, expect, it } from 'vitest';
import { parseDoctorVersions } from '../core/doctor';
import { buildAddCommand, buildUpgradeCommand, formatCommand } from '../versions/pub-command';
import { cacheFresh, parseLatest } from '../versions/pub-latest';
import { decideNudge, NudgeInput, SNOOZE_MS } from '../versions/nudge-logic';
import { parseLock, parsePubspec } from '../versions/pubspec-parse';
import { compareVersions, constraintAllows, isOlder, maxVersion } from '../versions/semver';
import { findingMinVersion, upgradeNote } from '../versions/needs-upgrade';
import { ProjectUtilsInfo, formatVersionLine } from '../versions/version-info';
import { scanWorkspaceFolder } from '../versions/workspace-scan';
import { Finding } from '../core/types';

const R = { startLine: 1, startCol: 1, endLine: 1, endCol: 2 };

describe('pubspec parsing', () => {
  it('hosted shorthand, quoted ranges, dev_dependencies and comments', () => {
    expect(parsePubspec('name: a\ndependencies:\n  saropa_dart_utils: ^2.0.0 # latest\n').dependency).toEqual({ section: 'dependencies', source: 'hosted', constraint: '^2.0.0' });
    expect(parsePubspec('dependencies:\n  saropa_dart_utils: ">=2.0.0 <3.0.0"\n').dependency?.constraint).toBe('>=2.0.0 <3.0.0');
    expect(parsePubspec('dev_dependencies:\n  saropa_dart_utils: any\n').dependency).toMatchObject({ section: 'dev_dependencies', constraint: 'any' });
  });
  it('hosted long form, path, git (short and long)', () => {
    expect(parsePubspec('dependencies:\n  saropa_dart_utils:\n    hosted: https://x.dev\n    version: ^1.2.3\n').dependency).toMatchObject({ source: 'hosted', constraint: '^1.2.3' });
    expect(parsePubspec('dependencies:\n  saropa_dart_utils:\n    path: ../saropa_dart_utils\n').dependency).toMatchObject({ source: 'path', path: '../saropa_dart_utils' });
    expect(parsePubspec('dependencies:\n  saropa_dart_utils:\n    git: https://github.com/saropa/saropa_dart_utils\n').dependency).toMatchObject({ source: 'git', git: 'https://github.com/saropa/saropa_dart_utils' });
    expect(parsePubspec('dependencies:\n  saropa_dart_utils:\n    git:\n      url: https://g.com/x\n      ref: main\n').dependency).toMatchObject({ source: 'git', git: 'https://g.com/x' });
  });
  it('absent, overrides, flutter and workspace', () => {
    const none = parsePubspec('name: app\ndependencies:\n  http: ^1.0.0\n');
    expect(none.dependency).toBeUndefined(); expect(none.hasFlutter).toBe(false);
    expect(parsePubspec('dependency_overrides:\n  saropa_dart_utils:\n    path: ../u\n').override).toMatchObject({ source: 'path' });
    expect(parsePubspec('dependencies:\n  flutter:\n    sdk: flutter\n').hasFlutter).toBe(true);
    const ws = parsePubspec('name: root\nworkspace:\n  - packages/a\n  - "packages/b"\nresolution: workspace\n');
    expect(ws.workspaceMembers).toEqual(['packages/a', 'packages/b']); expect(ws.resolvesToWorkspace).toBe(true);
  });
  it('lockfile', () => {
    const lock = 'packages:\n  http:\n    dependency: "direct main"\n    description:\n      name: http\n    source: hosted\n    version: "1.2.0"\n  saropa_dart_utils:\n    dependency: "direct main"\n    description:\n      path: "../u"\n      relative: true\n    source: path\n    version: "2.0.0"\nsdks:\n  dart: ">=3.0.0 <4.0.0"\n';
    const m = parseLock(lock);
    expect(m.get('saropa_dart_utils')).toEqual({ version: '2.0.0', source: 'path' });
    expect(m.get('http')?.version).toBe('1.2.0');
    expect(parseLock('garbage').size).toBe(0);
  });
});

describe('workspace discovery (melos / pub workspaces)', () => {
  it('finds several pubspecs, uses the root lockfile, skips the package itself', async () => {
    const root = await fs.mkdtemp(path.join(os.tmpdir(), 'ws-'));
    const w = async (p: string, t: string): Promise<void> => { await fs.mkdir(path.dirname(path.join(root, p)), { recursive: true }); await fs.writeFile(path.join(root, p), t); };
    await w('pubspec.yaml', 'name: root\nworkspace:\n  - packages/a\n  - packages/b\n');
    await w('pubspec.lock', 'packages:\n  saropa_dart_utils:\n    source: hosted\n    version: "1.9.0"\n');
    await w('packages/a/pubspec.yaml', 'name: a\nresolution: workspace\ndependencies:\n  saropa_dart_utils: ^1.9.0\n  flutter:\n    sdk: flutter\n');
    await w('packages/b/pubspec.yaml', 'name: b\nresolution: workspace\ndependencies:\n  http: ^1.0.0\n');
    await w('packages/u/pubspec.yaml', 'name: saropa_dart_utils\n');
    await w('node_modules/x/pubspec.yaml', 'name: nope\n');
    const rows = await scanWorkspaceFolder(root);
    expect(rows.map((r) => r.pubspec).sort()).toEqual(['packages/a/pubspec.yaml', 'packages/b/pubspec.yaml', 'pubspec.yaml']);
    const a = rows.find((r) => r.name === 'a');
    expect(a).toMatchObject({ installed: true, resolved: '1.9.0', hasFlutter: true, source: 'hosted' });
    expect(rows.find((r) => r.name === 'root')?.aggregator).toBe(true);
    await fs.rm(root, { recursive: true });
  });
});

describe('versions', () => {
  it('compares including pre-releases and rejects junk', () => {
    expect(compareVersions('1.2.3', '1.10.0')).toBe(-1);
    expect(compareVersions('2.0.0-beta.1', '2.0.0')).toBe(-1);
    expect(compareVersions('2.0.0+5', '2.0.0')).toBe(0);
    expect(compareVersions('x', '1.0.0')).toBeUndefined();
    expect(isOlder('1.9.9', '2.0.0')).toBe(true);
    expect(maxVersion('1.0.0', '2.0.0')).toBe('2.0.0'); expect(maxVersion(undefined, '1.0.0')).toBe('1.0.0'); expect(maxVersion('bad', undefined)).toBeUndefined();
  });
  it('constraints', () => {
    expect(constraintAllows('^2.0.0', '2.5.0')).toBe(true);
    expect(constraintAllows('^1.2.0', '2.0.0')).toBe(false);
    expect(constraintAllows('^0.3.0', '0.4.0')).toBe(false);
    expect(constraintAllows('>=1.0.0 <2.0.0', '1.5.0')).toBe(true);
    expect(constraintAllows('any', '9.0.0')).toBe(true);
    expect(constraintAllows('weird!', '1.0.0')).toBeUndefined();
  });
  it('parses pub.dev and doctor output', () => {
    expect(parseLatest('{"latest":{"version":"2.1.0"}}')).toBe('2.1.0');
    expect(parseLatest('{"latest":{"version":"not a version"}}')).toBeUndefined();
    expect(parseLatest('<html>')).toBeUndefined();
    expect(cacheFresh({ at: 1000, version: '1.0.0' }, 2000)).toBe(true);
    expect(cacheFresh({ at: 1000 }, 1000 + 25 * 3600 * 1000)).toBe(false);
    expect(cacheFresh(undefined, 1)).toBe(false);
    const doc = JSON.stringify({ checks: [{ id: 'versions', data: { scanner: '0.2.0', locked: null, catalogTarget: '2.0.0' } }] });
    expect(parseDoctorVersions(doc)).toEqual({ catalogTarget: '2.0.0', locked: undefined, scanner: '0.2.0' });
    expect(parseDoctorVersions('nope')).toEqual({});
    expect(parseDoctorVersions('{"checks":[]}').catalogTarget).toBeUndefined();
  });
  it('reads doctor versions past dart run build notices', () => {
    // First run of `dart run` prints build progress on stdout, ahead of the pretty-printed report.
    const report = JSON.stringify({ checks: [{ id: 'versions', data: { scanner: '0.2.0', locked: '1.9.0', catalogTarget: '2.0.0' } }] }, null, 2);
    const out = `Building package executable...\nBuilt saropa_scan:saropa_scan.\n${report}\n`;
    expect(parseDoctorVersions(out)).toEqual({ catalogTarget: '2.0.0', locked: '1.9.0', scanner: '0.2.0' });
  });
});

const proj = (o: Partial<ProjectUtilsInfo>): ProjectUtilsInfo => ({ pubspec: 'pubspec.yaml', hasFlutter: false, aggregator: false, installed: true, overridden: false, source: 'hosted', resolved: '1.0.0', ...o });
const base: NudgeInput = { projects: [proj({})], opportunities: 3, catalogTarget: '2.0.0', enabled: true, trusted: true, dismissed: false, now: 1000, shownThisSession: false };

describe('nudge decision', () => {
  it('upgrade when older than the catalog target; none when current', () => {
    expect(decideNudge(base)).toMatchObject({ kind: 'upgrade', to: '2.0.0', source: 'catalog' });
    expect(decideNudge({ ...base, projects: [proj({ resolved: '2.0.0' })] })).toMatchObject({ kind: 'none', reason: 'up to date' });
    expect(decideNudge({ ...base, projects: [proj({ resolved: '2.3.0' })] }).kind).toBe('none');
  });
  it('pub.dev latest only matters when provided, and is labelled', () => {
    expect(decideNudge({ ...base, latest: '2.4.0' })).toMatchObject({ kind: 'upgrade', to: '2.4.0', source: 'pub.dev' });
    expect(decideNudge({ ...base, projects: [proj({ resolved: '2.0.0' })], latest: '2.4.0' })).toMatchObject({ kind: 'upgrade', to: '2.4.0' });
  });
  it('never nudges path dependencies or unlocked ones', () => {
    expect(decideNudge({ ...base, projects: [proj({ source: 'path' })] }).kind).toBe('none');
    expect(decideNudge({ ...base, projects: [proj({ resolved: undefined })] }).kind).toBe('none');
  });
  it('add only when absent and findings suggest it; aggregators excluded', () => {
    const absent = [proj({ installed: false, resolved: undefined }), proj({ pubspec: 'r/pubspec.yaml', installed: false, aggregator: true })];
    const d = decideNudge({ ...base, projects: absent });
    expect(d.kind).toBe('add'); expect(d.kind === 'add' && d.targets).toHaveLength(1);
    expect(decideNudge({ ...base, projects: absent, opportunities: 0 }).kind).toBe('none');
    expect(decideNudge({ ...base, projects: [] }).kind).toBe('none');
  });
  it('once per session, snooze, dismissed, disabled, untrusted', () => {
    expect(decideNudge({ ...base, shownThisSession: true })).toMatchObject({ reason: 'shown this session' });
    expect(decideNudge({ ...base, snoozedUntil: 1000 + SNOOZE_MS })).toMatchObject({ reason: 'snoozed' });
    expect(decideNudge({ ...base, snoozedUntil: 999 }).kind).toBe('upgrade');
    expect(decideNudge({ ...base, dismissed: true })).toMatchObject({ reason: 'dismissed' });
    expect(decideNudge({ ...base, enabled: false }).kind).toBe('none');
    expect(decideNudge({ ...base, trusted: false })).toMatchObject({ reason: 'untrusted' });
  });
});

describe('pub commands', () => {
  it('dart vs flutter, add and upgrade, exact text', () => {
    expect(formatCommand(buildAddCommand(false))).toBe('dart pub add saropa_dart_utils');
    expect(formatCommand(buildAddCommand(true))).toBe('flutter pub add saropa_dart_utils');
    const dep = { section: 'dependencies' as const, source: 'hosted' as const, constraint: '^1.2.0' };
    expect(formatCommand(buildUpgradeCommand(true, dep, '1.5.0'))).toBe('flutter pub upgrade saropa_dart_utils');
    expect(formatCommand(buildUpgradeCommand(false, dep, '2.0.0'))).toBe('dart pub upgrade --major-versions saropa_dart_utils');
    expect(formatCommand(buildUpgradeCommand(false, undefined, undefined))).toBe('dart pub upgrade saropa_dart_utils');
  });
});

describe('version line and needs-upgrade', () => {
  it('formats the status line', () => {
    expect(formatVersionLine({ projects: [proj({})], catalogTarget: '2.0.0', installedVersion: '1.0.0' })).toBe('saropa_dart_utils 1.0.0 (catalog built for 2.0.0)');
    expect(formatVersionLine({ projects: [proj({ installed: false })], catalogTarget: '2.0.0' })).toContain('not a dependency');
    expect(formatVersionLine({ projects: [] })).toContain('catalog version unknown');
  });
  it('tolerates the missing field and notes older installs', () => {
    const f = (o: object): Finding => ({ kind: 'replaceable', ruleId: 'a.b', file: 'x.dart', range: R, severity: 'info', message: 'm', ...o });
    expect(findingMinVersion(f({}))).toBeUndefined();
    expect(upgradeNote(f({}), '1.0.0')).toBeUndefined();
    expect(upgradeNote(f({ requiresVersion: '2.1.0' }), '2.0.0')).toBe('needs upgrade to >= 2.1.0');
    expect(upgradeNote(f({ needsUpgrade: { minVersion: '>=2.1.0' } }), '2.1.0')).toBeUndefined();
    expect(upgradeNote(f({ requiresVersion: '2.1.0' }), undefined)).toBeUndefined();
    expect(findingMinVersion(f({ requiresVersion: '--evil' }))).toBeUndefined();
  });
});
