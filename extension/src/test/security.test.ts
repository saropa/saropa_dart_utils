import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { describe, expect, it } from 'vitest';
import { readFileSync } from 'fs';
import { actionableDartRunError, fallbackScannerCwd, formatCommandLine, planSpawn, resolveRunCwd, validateCommand } from '../core/spawn-safety';
import { isSafeRelativePath, readJsonCapped, resolveInsideWorkspace } from '../core/safe-path';
import { UNTRUSTED_MESSAGE, UntrustedWorkspaceError, assertTrusted } from '../core/trust';
import { CliScannerClient } from '../core/scanner-client';
import { parseFindings } from '../core/cli';
import { readLastRun } from '../core/run-log';
import { DEFAULTS } from '../core/settings';
import { FindingStore } from '../core/store';
import { ScanService } from '../scan/scan-service';
import { ScannerClient } from '../core/types';
import { Token } from '../core/cancel-token';
import { parseConfigMessage } from '../config-screen/config-messages';
import { parseReportMessage } from '../report/report-messages';

describe('package.json security manifest', () => {
  const pkg = JSON.parse(readFileSync(path.join(__dirname, '../../package.json'), 'utf8'));
  const props = pkg.contributes.configuration.properties;
  it('executable-running settings are machine scoped', () => {
    expect(props['saropaUtils.command'].scope).toBe('machine');
    expect(props['saropaUtils.scannerPath'].scope).toBe('machine');
  });
  it('declares limited untrusted and no virtual workspace support', () => {
    expect(pkg.capabilities.untrustedWorkspaces.supported).toBe('limited');
    expect(pkg.capabilities.untrustedWorkspaces.restrictedConfigurations).toEqual(
      expect.arrayContaining(['saropaUtils.command', 'saropaUtils.scannerPath']));
    expect(pkg.capabilities.virtualWorkspaces.supported).toBe(false);
  });
});

describe('trust gating', () => {
  it('assertTrusted throws when untrusted', () => {
    expect(() => assertTrusted(() => false)).toThrow(UntrustedWorkspaceError);
    expect(() => assertTrusted(() => true)).not.toThrow();
  });
  it('client refuses to spawn when untrusted', async () => {
    const c = new CliScannerClient(() => ({ command: 'node -e 1', scannerPath: '', isTrusted: () => false }));
    await expect(c.refreshCatalog(os.tmpdir(), new Token())).rejects.toThrow(UNTRUSTED_MESSAGE);
  });
  it('service reports untrusted without calling the client', async () => {
    let called = 0;
    const boom = async (): Promise<never> => { called++; throw new Error('x'); };
    const client = { scan: boom, dupes: boom, fix: boom, refreshCatalog: boom, excludeList: boom, excludeAdd: boom, excludeRemove: boom, doctor: boom, explain: boom } as unknown as ScannerClient;
    const s = new ScanService({ client, store: new FindingStore(), root: () => '/w', settings: () => DEFAULTS, excludes: () => [], log: () => undefined, isTrusted: () => false });
    await s.run('scan');
    expect(called).toBe(0);
    expect(s.progress.error).toBe(UNTRUSTED_MESSAGE);
  });
});

describe('command validation and arg building', () => {
  it('accepts the default command', () => {
    expect(validateCommand('dart run saropa_scan:saropa_scan')).toMatchObject({ ok: true, exe: 'dart', args: ['run', 'saropa_scan:saropa_scan'] });
  });
  it('rejects shell metacharacters and control characters', () => {
    for (const c of ['dart; calc', 'dart && calc', 'dart | x', 'dart `x`', 'dart $(x)', 'dart > f', 'dart\nx', '', '   ']) {
      expect(validateCommand(c).ok, c).toBe(false);
    }
  });
  it('routes .bat on win32 through the strict path and allows .exe with backslashes', () => {
    expect(validateCommand('C:\\tools\\flutter.bat run', 'win32').ok).toBe(true);
    expect(validateCommand('C:\\tools\\flutter.bat run %X%', 'win32').ok).toBe(false);
    expect(validateCommand('C:\\dart\\bin\\dart.exe run x', 'win32').ok).toBe(true);
  });
  it('keeps hostile file names as single array elements and shows the exact command', () => {
    const plan = planSpawn('dart run x', ['scan', 'a&calc.dart', 'b c.dart']);
    expect(plan.args).toEqual(['run', 'x', 'scan', 'a&calc.dart', 'b c.dart']);
    expect(plan.display).toBe('dart run x scan a&calc.dart "b c.dart"');
    expect(formatCommandLine('a', [''])).toBe('a ""');
    expect(planSpawn('x; y', []).ok).toBe(false);
  });
  it('client spawns with shell:false (metacharacter file name is inert)', async () => {
    const script = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'saropa-arg-')), 'echo.js');
    fs.writeFileSync(script, "process.stdout.write(process.argv.slice(2).join('|'));");
    const c = new CliScannerClient(() => ({ command: `"${process.execPath}" "${script}"`, scannerPath: '' }));
    const out = await c.refreshCatalog(os.tmpdir(), new Token()).catch((e: Error) => e.message);
    expect(String(out)).toContain('catalog|--refresh');
  });
});

describe('path validation', () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'saropa-sec-'));
  const root = path.join(tmp, 'ws');
  const outside = path.join(tmp, 'outside.txt');
  fs.mkdirSync(path.join(root, 'lib'), { recursive: true });
  fs.writeFileSync(path.join(root, 'lib', 'a.dart'), 'x');
  fs.writeFileSync(outside, 'secret');
  let linked = true;
  try { fs.symlinkSync(outside, path.join(root, 'lib', 'link.dart')); } catch { linked = false; }

  it('accepts only workspace-relative paths', () => {
    expect(isSafeRelativePath('lib/a.dart')).toBe(true);
    for (const p of ['../x', '/etc/passwd', 'C:\\x', 'C:x', '\\\\srv\\share', 'a/../../b', 'a\0b', '']) { expect(isSafeRelativePath(p), p).toBe(false); }
  });
  it('resolves real paths inside the workspace only', () => {
    expect(resolveInsideWorkspace(root, 'lib/a.dart')).toBe(fs.realpathSync(path.join(root, 'lib', 'a.dart')));
    expect(resolveInsideWorkspace(root, '../outside.txt')).toBeUndefined();
    expect(resolveInsideWorkspace(root, 'lib/missing.dart')).toBeUndefined();
    if (linked) { expect(resolveInsideWorkspace(root, 'lib/link.dart')).toBeUndefined(); }
  });
  it('drops findings with unsafe paths from CLI output', () => {
    const f = (file: string): object => ({ kind: 'replaceable', ruleId: 'r', file, message: 'm', severity: 'info', range: { startLine: 1, startCol: 1, endLine: 1, endCol: 2 } });
    expect(parseFindings(JSON.stringify([f('lib/a.dart'), f('../../etc/passwd'), f('/abs')]))).toHaveLength(1);
  });
  it('caps and validates .saropa/scan JSON', () => {
    const dir = path.join(root, '.saropa', 'scan'); fs.mkdirSync(dir, { recursive: true });
    const lr = path.join(dir, 'last_run.json');
    fs.writeFileSync(lr, JSON.stringify({ findings: [{ bad: 1 }, { kind: 'replaceable', ruleId: 'r', file: '../x', message: 'm', range: { startLine: 1, startCol: 1, endLine: 1, endCol: 1 } }] }));
    expect(readLastRun(root)).toEqual([]);
    expect(readJsonCapped(lr, 4)).toBeUndefined();
  });
});

describe('webview input and HTML safety', () => {
  it('ignores wrong types, prototype keys and unsafe open paths', () => {
    expect(parseConfigMessage({ type: '__proto__' })).toBeUndefined();
    expect(parseConfigMessage({ type: 'addExclude', glob: 5 })).toBeUndefined();
    expect(parseReportMessage({ type: 'open', file: '../x' })).toBeUndefined();
    expect(parseReportMessage(JSON.parse('{"__proto__":{"type":"ready"}}'))).toBeUndefined();
  });
});

describe('spawn safety without a shell', () => {
  it('accepts (x86) and % paths for direct spawns on every platform', () => {
    expect(validateCommand('"C:\\Program Files (x86)\\Dart\\bin\\dart.exe" run x', 'win32').ok).toBe(true);
    expect(validateCommand('"/opt/100%/dart" run x', 'linux').ok).toBe(true);
  });
  it('still rejects injection characters and control characters', () => {
    for (const c of ['dart a;b', 'dart a|b', 'dart $x', 'dart a\u0000b']) { expect(validateCommand(c, 'win32').ok, c).toBe(false); }
  });
});

describe('dart run fallback cwd', () => {
  it('uses tool/scanner only when scannerPath is empty and its pubspec declares saropa_scan', () => {
    const dir = path.join('/ws', 'tool', 'scanner');
    const at = (text: string) => (p: string): string | undefined => (p === path.join(dir, 'pubspec.yaml') ? text : undefined);
    expect(fallbackScannerCwd('/ws', '', at('name: saropa_scan\nversion: 0.1.0\n'))).toBe(dir);
    expect(fallbackScannerCwd('/ws', '', at('name: "saropa_scan" # tool\n'))).toBe(dir);
    expect(fallbackScannerCwd('/ws', '', () => undefined)).toBeUndefined();
    expect(fallbackScannerCwd('/ws', 'custom', at('name: saropa_scan\n'))).toBeUndefined();
  });
  it('does not hijack cwd for an unrelated tool/scanner package', () => {
    const other = (): string => 'name: my_scanner\nversion: 1.0.0\n';
    expect(fallbackScannerCwd('/ws', '', other)).toBeUndefined();
    expect(fallbackScannerCwd('/ws', '', () => 'name: saropa_scan_extra\n')).toBeUndefined();
    expect(resolveRunCwd('/ws', '', other)).toBe('/ws');
  });
  it('resolveRunCwd: root for resolved binaries, tool/scanner fallback, explicit path wins', () => {
    const dir = path.join('/ws', 'tool', 'scanner');
    const has = (p: string): string | undefined => (p === path.join(dir, 'pubspec.yaml') ? 'name: saropa_scan\n' : undefined);
    expect(resolveRunCwd('/ws', undefined, has)).toBe('/ws');
    expect(resolveRunCwd('/ws', '', has)).toBe(dir);
    expect(resolveRunCwd('/ws', '', () => undefined)).toBe('/ws');
    expect(resolveRunCwd('/ws', 'custom', has)).toBe(path.resolve('/ws', 'custom'));
  });
  it('adds setting guidance only to package-not-found errors', () => {
    expect(actionableDartRunError('Could not find package saropa_scan')).toContain('saropaUtils.scannerPath');
    expect(actionableDartRunError('Could not find package saropa_scan')).toContain('saropaUtils.cli.path');
    expect(actionableDartRunError('boom')).toBe('boom');
  });
});
