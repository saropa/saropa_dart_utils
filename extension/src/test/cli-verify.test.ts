/** The "Set Up Scanner" launch check against real processes, and the remedy named for each scanner origin. */
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterAll, describe, expect, it, vi } from 'vitest';

// Mirrors vscode.l10n.t without a bundle: the English source with {n} placeholders filled.
const warned = vi.hoisted(() => vi.fn());
vi.mock('vscode', () => ({ workspace: { isTrusted: true }, window: { showWarningMessage: (...a: unknown[]) => warned(...a) }, l10n: { t: (s: string, ...a: unknown[]) => s.replace(/\{(\d+)\}/g, (_m, i: string) => String(a[Number(i)])) } }));

import { CliResolution, CliSource } from '../cli/cli-discovery';
import { confirmScanner, remedy } from '../cli/cli-verify';
import { launchFailure } from '../cli/cli-verify-launch';

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'saropa-verify-'));

/** A "scanner" that is a node script with the given body. */
function scanner(body: string): CliResolution {
  const script = path.join(fs.mkdtempSync(path.join(dir, 'cli-')), 'fake.js');
  fs.writeFileSync(script, body);
  return { source: 'built', exe: process.execPath, args: [script], display: 'fake' };
}

describe('launch check', () => {
  afterAll(() => fs.rmSync(dir, { recursive: true, force: true }));

  it('accepts a scanner that prints its version', async () => {
    await expect(launchFailure(scanner("console.log('saropa_scan 0.3.0')"), dir)).resolves.toBeUndefined();
  });
  it('reports a failing exit with the output', async () => {
    await expect(launchFailure(scanner("console.error('bad image'); process.exitCode = 3"), dir)).resolves.toBe('--version exited with code 3: bad image');
  });
  it('rejects a program that exits 0 without being the scanner', async () => {
    await expect(launchFailure(scanner("console.log('hello')"), dir)).resolves.toContain('hello');
  });
  it('reports a file that cannot be launched', async () => {
    await expect(launchFailure({ source: 'setting', exe: path.join(dir, 'missing'), args: [], display: 'x' }, dir)).resolves.toContain('ENOENT');
  });
  it('gives up on a program that never answers', async () => {
    await expect(launchFailure(scanner('setInterval(() => undefined, 1000)'), dir, { limitMs: 50 })).resolves.toContain('no answer within 50 ms');
  }, 30_000);
});

describe('setup that ends without a scanner file', () => {
  for (const source of ['build', 'download'] as const) {
    it(`warns without launching or advising deletion (${source})`, async () => {
      warned.mockReset();
      const log: string[] = [];
      await expect(confirmScanner({ source, args: [], display: 'not installed' }, { log: (l) => log.push(l), showLog: () => undefined })).resolves.toBe(false);
      expect(String(warned.mock.calls[0]?.[0])).toContain('no scanner file was found');
      expect(String(warned.mock.calls[0]?.[0])).not.toContain('Delete');
      expect(log).toEqual(['cli setup: not installed: no scanner file after setup']);
    });
  }
});

describe('remedy per scanner origin', () => {
  const of = (source: CliSource): string => remedy({ source, exe: path.join('store', 'v1', 'saropa_scan'), args: [], display: 'x' });

  it('names what repairs each origin', () => {
    expect(of('setting')).toContain('saropaUtils.cli.path');
    expect(of('bundled')).toContain('Reinstall or update the extension');
    expect(of('path')).toContain(`Replace or remove ${path.join('store', 'v1', 'saropa_scan')}`);
    for (const source of ['cached', 'built'] as const) { expect(of(source)).toContain(`Delete the folder ${path.join('store', 'v1')},`); }
  });
});
