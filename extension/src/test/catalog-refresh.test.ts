/** "Refresh Catalog" against a fake CLI, so the refusal handling is covered without a compiled scanner. */
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterAll, describe, expect, it } from 'vitest';
import { Token } from '../core/cancel-token';
import { CATALOG_NOT_REGENERATED, CliScannerClient } from '../core/scanner-client';

// The CLI's literal refusal, written out rather than imported: a drifting client constant must fail here.
const REFUSAL = 'Cannot find the library lib/ directory; pass --lib.';
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'saropa-catalog-'));

/** A client whose "scanner" is a node script: `catalog --refresh` fails with `stderr`, plain `catalog` prints a summary. */
function clientRefusing(stderr: string): CliScannerClient {
  const script = path.join(fs.mkdtempSync(path.join(dir, 'cli-')), 'fake.js');
  fs.writeFileSync(script, `if (process.argv.includes('--refresh')) { process.stderr.write(${JSON.stringify(`${stderr}\n`)}); process.exitCode = 2; }
else { process.stdout.write('3 matchable rules'); }`);
  return new CliScannerClient(() => ({ command: `"${process.execPath}" "${script}"`, scannerPath: '' }));
}

describe('refreshCatalog', () => {
  afterAll(() => fs.rmSync(dir, { recursive: true, force: true }));

  it('turns the missing-library-source refusal into a notice followed by the loaded catalog', async () => {
    const out = await clientRefusing(`Error: ${REFUSAL}`).refreshCatalog(dir, new Token());
    expect(out).toBe(`${CATALOG_NOT_REGENERATED}\n3 matchable rules`);
  });

  it('still rejects every other failure', async () => {
    await expect(clientRefusing('Error: disk full').refreshCatalog(dir, new Token())).rejects.toThrow('disk full');
  });
});
