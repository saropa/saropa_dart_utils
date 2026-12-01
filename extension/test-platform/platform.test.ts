/** Simulates Windows/macOS inputs on any host (pure modules only; see plans/scanner/PLATFORM_REVIEW.md). */
import { afterEach, describe, expect, it, vi } from 'vitest';
import * as path from 'path';
import { assetKey, discoverCli, DiscoveryDeps, exeName, platformKey } from '../src/cli/cli-discovery';
import { globForPath, matchesGlob, validateGlob } from '../src/exclude/exclude-glob';
import { splitCommand } from '../src/core/cli';
import { isSafeRelativePath } from '../src/core/safe-path';
import { planSpawn, validateCommand } from '../src/core/spawn-safety';

vi.mock('child_process', async (orig) => ({ ...(await orig<typeof import('child_process')>()), spawn: vi.fn(() => ({ on: vi.fn() })) }));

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
  it('rejects .cmd/.bat launchers on windows only', () => {
    expect(validateCommand('C:\\flutter\\bin\\dart.bat run x', 'win32').ok).toBe(false);
    expect(validateCommand('/usr/local/bin/dart.bat run x', 'linux').ok).toBe(true);
  });
  it('keeps backslash paths intact when quoted', () => {
    expect(splitCommand('"C:\\Program Files\\Dart\\bin\\dart.exe" run saropa_scan')).toEqual(['C:\\Program Files\\Dart\\bin\\dart.exe', 'run', 'saropa_scan']);
    const plan = planSpawn('"C:\\Program Files\\Dart\\bin\\dart.exe" run saropa_scan', ['scan'], 'win32');
    expect(plan.ok).toBe(true);
    expect(plan.exe).toBe('C:\\Program Files\\Dart\\bin\\dart.exe');
  });
  // BUG (medium, Windows): META contains ( ) so the default 32-bit Program Files location is refused.
  it.fails('accepts "C:\\Program Files (x86)\\..." executables', () => {
    expect(validateCommand('"C:\\Program Files (x86)\\Dart\\bin\\dart.exe" run x', 'win32').ok).toBe(true);
  });
  // BUG (low, Windows): '%' and '!' are legal in Windows paths (e.g. C:\100%\dart.exe) but refused although shell:false.
  it.fails('accepts a literal % in a path (no shell involved)', () => {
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
  // KNOWN GAP (low, macOS/Windows): matching is case-sensitive, unlike the host file system.
  it('is case-sensitive today', () => {
    expect(matchesGlob('Lib/**', 'lib/a.dart')).toBe(false);
  });
});

describe('killTree', () => {
  afterEach(() => vi.restoreAllMocks());
  it('uses taskkill /T /F on win32 and never process.kill(-pid)', async () => {
    const cp = await import('child_process');
    const { killTree } = await import('../src/cli/cli-node');
    const spy = vi.spyOn(process, 'kill').mockImplementation(() => true);
    killTree({ pid: 4242, exitCode: null, kill: vi.fn() } as never, 'win32');
    expect(cp.spawn).toHaveBeenCalledWith('taskkill', ['/pid', '4242', '/T', '/F'], expect.objectContaining({ windowsHide: true }));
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
