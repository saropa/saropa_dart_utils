/** `doctor` against a fake CLI: a printed report counts whatever the exit code; anything else still rejects. */
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterAll, describe, expect, it } from 'vitest';
import { Token } from '../core/cancel-token';
import { CliScannerClient } from '../core/scanner-client';

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'saropa-doctor-'));

/** A client whose "scanner" is a node script printing `stdout` and exiting with `code`. */
function clientExiting(code: number, stdout: string, stderr = ''): CliScannerClient {
  const script = path.join(fs.mkdtempSync(path.join(dir, 'cli-')), 'fake.js');
  fs.writeFileSync(script, `process.stdout.write(${JSON.stringify(stdout)}); process.stderr.write(${JSON.stringify(stderr)}); process.exitCode = ${code};`);
  return new CliScannerClient(() => ({ command: `"${process.execPath}" "${script}"`, scannerPath: '' }));
}

describe('doctor exit codes', () => {
  afterAll(() => fs.rmSync(dir, { recursive: true, force: true }));
  const report = JSON.stringify({ scanner: '0.3.0', ok: false, blockers: 1, warnings: 0, checks: [] });

  it('returns the report when blockers make the scanner exit 2', async () => {
    await expect(clientExiting(2, report).doctor(dir, new Token())).resolves.toBe(report);
  });
  it('returns a report printed with exit 1', async () => {
    await expect(clientExiting(1, report).doctor(dir, new Token())).resolves.toBe(report);
  });
  // Exit 1 used to count as success whatever was printed, which dropped stderr.
  it('rejects exit 1 without a report, carrying stderr', async () => {
    await expect(clientExiting(1, '', 'Unhandled exception: boom').doctor(dir, new Token())).rejects.toThrow('Unhandled exception: boom');
    await expect(clientExiting(1, 'half a rep', 'why it died').doctor(dir, new Token())).rejects.toThrow('why it died');
    await expect(clientExiting(1, '').doctor(dir, new Token())).rejects.toThrow('exit code 1');
  });
  it('rejects exit 2 without a report', async () => {
    await expect(clientExiting(2, 'boom').doctor(dir, new Token())).rejects.toThrow('boom');
  });
});
