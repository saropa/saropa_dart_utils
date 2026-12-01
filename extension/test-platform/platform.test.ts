/** Simulates Windows/macOS inputs on any host (pure modules only; see plans/scanner/PLATFORM_REVIEW.md). */
import { afterEach, describe, expect, it, vi } from 'vitest';
import * as path from 'path';
import { assetKey, discoverCli, resolveDartLauncher, DiscoveryDeps, exeName, platformKey } from '../src/cli/cli-discovery';
import { defaultCaseInsensitive, globForPath, matchesGlob, validateGlob } from '../src/exclude/exclude-glob';
import { splitCommand } from '../src/core/cli';
import { isSafeRelativePath, relativeInside } from '../src/core/safe-path';
import { planSpawn, validateCommand, wrapBatchLauncher } from '../src/core/spawn-safety';

vi.mock('child_process', async (orig) => ({ ...(await orig<typeof import('child_process')>()), spawn: vi.fn(() => ({ on: vi.fn() })), execFile: vi.fn() }));

describe('executable naming per platform', () => {
  it('uses .exe only on win32', () => {
    expect(exeName('win32')).toBe('saropa_scan.exe');
    expect(exeName('darwin')).toBe('saropa_scan');
    expect(exeName('linux')).toBe('saropa_scan');
  });
  it('asset and bundle keys match vsce targets / release names', () => {
    expect(platformKey('win32', 'x64')).toBe('win32-x64');
    expect(platformKey('darwin', 'arm64')).toBe('darwin-arm64');
    expect(assetKey('win32', 'x64')).toBe('windows-x64');
    expect(assetKey('darwin', 'arm64')).toBe('macos-arm64');
  });
  it('discovery looks for the .exe on windows', async () => {
    const asked: string[] = [];
    const d: DiscoveryDeps = {
      platform: 'win32', arch: 'x64', extensionPath: 'C:\\ext', settingPath: '', downloadDeclined: false, legacyCommand: 'dart run x',
      isFile: async () => false, listDir: async () => [], which: async (n) => { asked.push(n); return undefined; },
    };
    await discoverCli(d);
    expect(asked).toEqual(['saropa_scan.exe']);
  });
});

describe('command validation', () => {
  it('allows .bat on windows only through the strict cmd.exe path; plain file on linux', () => {
    expect(validateCommand('C:\\flutter\\bin\\dart.bat run x', 'win32').ok).toBe(true);
    expect(validateCommand('"C:\\fl%PATH%\\dart.bat" run x', 'win32').ok).toBe(false);
    expect(validateCommand('C:\\flutter\\bin\\dart.bat run x&calc', 'win32').ok).toBe(false);
    expect(validateCommand('/usr/local/bin/dart.bat run x', 'linux').ok).toBe(true);
  });
  it('wraps .bat as cmd.exe /d /s /c with a verbatim, fully quoted line and refuses unsafe tokens', () => {
    const w = wrapBatchLauncher('C:\\flutter\\bin\\dart.bat', ['run', 'my file.dart'], 'win32');
    expect(w).toMatchObject({ ok: true, exe: 'cmd.exe', verbatim: true });
    expect(w.args).toEqual(['/d', '/s', '/c', '""C:\\flutter\\bin\\dart.bat" "run" "my file.dart""']);
    expect(wrapBatchLauncher('C:\\f\\dart.bat', ['a"&calc'], 'win32').ok).toBe(false);
    expect(wrapBatchLauncher('C:\\f\\dart.exe', ['x'], 'win32')).toMatchObject({ exe: 'C:\\f\\dart.exe', verbatim: false });
    expect(wrapBatchLauncher('/x/dart.bat', ['x'], 'linux').exe).toBe('/x/dart.bat');
  });
  it('keeps backslash paths intact when quoted', () => {
    expect(splitCommand('"C:\\Program Files\\Dart\\bin\\dart.exe" run saropa_scan')).toEqual(['C:\\Program Files\\Dart\\bin\\dart.exe', 'run', 'saropa_scan']);
    const plan = planSpawn('"C:\\Program Files\\Dart\\bin\\dart.exe" run saropa_scan', ['scan'], 'win32');
    expect(plan.ok).toBe(true);
    expect(plan.exe).toBe('C:\\Program Files\\Dart\\bin\\dart.exe');
  });
  // The 32-bit Program Files location: no shell is involved, so ( ) are inert.
  it('accepts "C:\\Program Files (x86)\\..." executables', () => {
    expect(validateCommand('"C:\\Program Files (x86)\\Dart\\bin\\dart.exe" run x', 'win32').ok).toBe(true);
  });
  // BUG (low, Windows): '%' and '!' are legal in Windows paths (e.g. C:\100%\dart.exe) but refused although shell:false.
  it('accepts a literal % in a path (no shell involved)', () => {
    expect(validateCommand('"C:\\100%\\dart.exe" run x', 'win32').ok).toBe(true);
  });
});

describe('workspace-relative path guards (win32 forms)', () => {
  for (const bad of ['C:\\Windows\\x.dart', 'c:x.dart', '\\\\server\\share\\x.dart', '\\x.dart', '..\\x.dart', 'a\\..\\..\\x', '/etc/x']) {
    it(`refuses ${JSON.stringify(bad)}`, () => expect(isSafeRelativePath(bad)).toBe(false));
  }
  it('accepts normal relative paths in either separator', () => {
    expect(isSafeRelativePath('lib\\src\\a.dart')).toBe(true);
    expect(isSafeRelativePath('lib/src/a.dart')).toBe(true);
  });
  it('win32 path semantics used by relative() normalisation', () => {
    const rel = path.win32.relative('C:\\repo', 'c:\\REPO\\lib\\a.dart').split(path.win32.sep).join('/');
    expect(rel).toBe('lib/a.dart');
  });
});

describe('exclude globs fed with windows paths', () => {
  it('matches backslash relative paths against forward-slash globs', () => {
    expect(matchesGlob('lib/gen/**', 'lib\\gen\\a.dart')).toBe(true);
    expect(globForPath('lib\\gen\\', true)).toBe('lib/gen/**');
  });
  it('refuses absolute / drive / backslash globs', () => {
    expect(validateGlob('C:\\x\\**').ok).toBe(false);
    expect(validateGlob('lib\\gen').ok).toBe(false);
  });
  it('is case-insensitive by default on win32/darwin hosts, case-sensitive on linux', () => {
    expect(defaultCaseInsensitive('win32')).toBe(true);
    expect(defaultCaseInsensitive('darwin')).toBe(true);
    expect(defaultCaseInsensitive('linux')).toBe(false);
    expect(matchesGlob('Lib/**', 'lib/a.dart', true)).toBe(true);
    expect(matchesGlob('lib/Gen', 'LIB/gen/a.dart', true)).toBe(true);
    expect(matchesGlob('Lib/**', 'lib/a.dart', false)).toBe(false);
    expect(matchesGlob('Lib/**', 'lib/a.dart')).toBe(defaultCaseInsensitive());
  });
});

describe('killTree', () => {
  afterEach(() => vi.restoreAllMocks());
  it('uses execFile taskkill /T /F (args array) on win32 and never process.kill(-pid)', async () => {
    const cp = await import('child_process');
    const { killTree } = await import('../src/cli/cli-node');
    const spy = vi.spyOn(process, 'kill').mockImplementation(() => true);
    killTree({ pid: 4242, exitCode: null, kill: vi.fn() } as never, 'win32');
    expect(cp.execFile).toHaveBeenCalledWith('taskkill', ['/pid', '4242', '/T', '/F'], expect.objectContaining({ windowsHide: true }), expect.any(Function));
    expect(spy).not.toHaveBeenCalled();
  });
  it('signals the process group on darwin/linux', async () => {
    const { killTree } = await import('../src/cli/cli-node');
    vi.useFakeTimers();
    const spy = vi.spyOn(process, 'kill').mockImplementation(() => true);
    killTree({ pid: 77, exitCode: null, signalCode: null, kill: vi.fn() } as never, 'darwin');
    expect(spy).toHaveBeenCalledWith(-77, 'SIGTERM');
    vi.useRealTimers();
  });
});

describe('legacy dart launcher on windows', () => {
  const mk = (files: string[], onPath: Record<string, string>): DiscoveryDeps => ({
    platform: 'win32', arch: 'x64', extensionPath: 'C:\\ext', settingPath: '', downloadDeclined: true, legacyCommand: 'dart run saropa_scan:saropa_scan',
    isFile: async (p) => files.includes(p), listDir: async () => [], which: async (n) => onPath[n],
  });
  it('prefers dart.exe on PATH', async () => {
    expect(await resolveDartLauncher(mk([], { 'dart.exe': 'C:\\dart\\bin\\dart.exe' }), 'dart')).toBe('C:\\dart\\bin\\dart.exe');
  });
  it('finds the SDK dart.exe next to flutter.bat/dart.bat', async () => {
    const sdk = 'C:\\flutter\\bin\\cache\\dart-sdk\\bin\\dart.exe';
    expect(await resolveDartLauncher(mk([sdk], { 'dart.bat': 'C:\\flutter\\bin\\dart.bat' }), 'dart')).toBe(sdk);
  });
  it('falls back to the .bat (spawned via cmd.exe) when no exe exists, and leaves other platforms alone', async () => {
    expect(await resolveDartLauncher(mk([], { 'dart.bat': 'C:\\flutter\\bin\\dart.bat' }), 'dart')).toBe('C:\\flutter\\bin\\dart.bat');
    expect(await resolveDartLauncher({ ...mk([], {}), platform: 'linux' }, 'dart')).toBe('dart');
    expect((await discoverCli(mk([], { 'dart.exe': 'C:\\d\\dart.exe' }))).exe).toBe('C:\\d\\dart.exe');
  });
});

describe('relativeInside (drive letters and case)', () => {
  it('matches a lower-case drive letter and different case on win32, keeping the file case', () => {
    expect(relativeInside('C:\\Repo', 'c:\\repo\\Lib\\A.dart', 'win32')).toBe('Lib/A.dart');
    expect(relativeInside('C:\\Repo', 'D:\\repo\\a.dart', 'win32')).toBeUndefined();
    expect(relativeInside('C:\\Repo', 'C:\\Repo2\\a.dart', 'win32')).toBeUndefined();
  });
  it('is case-sensitive on linux', () => {
    expect(relativeInside('/Repo', '/repo/a.dart', 'linux')).toBeUndefined();
    expect(relativeInside('/repo', '/repo/lib/a.dart', 'linux')).toBe('lib/a.dart');
  });
});
