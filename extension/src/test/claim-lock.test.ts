/** The claim between windows: exclusive creation, stale expiry, release of one's own claim only, and real competing processes. */
import { spawn } from 'node:child_process';
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import * as esbuild from 'esbuild';
import { afterAll, beforeEach, describe, expect, it } from 'vitest';
import { CLAIM_TTL_MS, claimLock } from '../core/claim-lock';

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'saropa-claim-'));
let dir = '';
beforeEach(() => { dir = fs.mkdtempSync(path.join(root, 'case-')); });
afterAll(() => fs.rmSync(root, { recursive: true, force: true }));

const lock = (owner: string, version = '1.0.0') => claimLock({ dir, version, owner });
/** Makes every claim on disk look `ms` old. */
function age(ms: number): void {
  const then = new Date(Date.now() - ms);
  for (const f of fs.readdirSync(dir)) { fs.utimesSync(path.join(dir, f), then, then); }
}

describe('claim lock', () => {
  it('admits one holder until it releases', () => {
    const a = lock('a'); const b = lock('b');
    expect(a.acquire()).toBe(true);
    expect(a.acquire()).toBe(true);
    expect(b.acquire()).toBe(false);
    a.release();
    expect(fs.readdirSync(dir)).toEqual([]);
    expect(b.acquire()).toBe(true);
  });
  it('creates a missing storage folder', () => {
    dir = path.join(dir, 'not', 'yet');
    expect(lock('a').acquire()).toBe(true);
  });
  it('takes over a stale claim under the next number', () => {
    lock('dead').acquire();
    age(CLAIM_TTL_MS);
    expect(lock('b').acquire()).toBe(true);
    expect(fs.readdirSync(dir)).toEqual(['self-check-1.0.0.claim.1']);
  });
  it('counts a claim whose owner is not written yet by the age of the file', () => {
    fs.writeFileSync(path.join(dir, 'self-check-1.0.0.claim.0'), '');
    expect(lock('b').acquire()).toBe(false);
  });
  it('keeps versions apart', () => {
    expect(lock('a', '1.0.0').acquire()).toBe(true);
    expect(lock('b', '1.0.1').acquire()).toBe(true);
  });
  it('a late release by a window that was taken over leaves the new claim', () => {
    const slow = lock('slow'); slow.acquire();
    age(CLAIM_TTL_MS);
    const next = lock('next'); next.acquire();
    slow.release();
    expect(lock('third').acquire()).toBe(false);
  });
  it('a late release never removes a later claim that reuses the same file name', () => {
    const slow = lock('slow'); slow.acquire();
    age(CLAIM_TTL_MS);
    const next = lock('next'); next.acquire(); next.release();
    const later = lock('later'); later.acquire();
    expect(fs.readdirSync(dir)).toEqual(['self-check-1.0.0.claim.0']);
    slow.release();
    expect(fs.readFileSync(path.join(dir, 'self-check-1.0.0.claim.0'), 'utf8')).toBe('later');
  });
  it('throws when the storage folder cannot be made', () => {
    const file = path.join(dir, 'f'); fs.writeFileSync(file, 'x'); dir = file;
    expect(() => lock('a').acquire()).toThrow();
  });
});

describe('claim lock across processes', () => {
  /** The lock compiled for plain node, so separate processes can race for it. */
  function compiled(): string {
    const out = path.join(root, 'claim-lock.cjs');
    esbuild.buildSync({ entryPoints: [path.join(__dirname, '..', 'core', 'claim-lock.ts')], outfile: out, format: 'cjs', platform: 'node', bundle: true });
    return out;
  }
  /** One process that spins until `start`, then tries once and prints the answer. It exits without releasing. */
  function contender(module: string, owner: number, start: number): Promise<string> {
    const code = `const {claimLock}=require(${JSON.stringify(module)});while(Date.now()<${start}){}` +
      `process.stdout.write(String(claimLock({dir:${JSON.stringify(dir)},version:'1.0.0',owner:'p${owner}'}).acquire()))`;
    return new Promise((resolve, reject) => {
      const child = spawn(process.execPath, ['-e', code]);
      let out = '';
      child.stdout.on('data', (d) => { out += d; }); child.stderr.on('data', (d) => { out += d; });
      child.on('error', reject); child.on('close', () => resolve(out));
    });
  }
  for (const [name, stale] of [['no claim yet', false], ['a stale claim', true]] as const) {
    it(`lets exactly one of six processes in with ${name}`, async () => {
      const module = compiled();
      if (stale) { lock('dead').acquire(); age(CLAIM_TTL_MS); }
      const start = Date.now() + 3000;
      const answers = await Promise.all(Array.from({ length: 6 }, (_v, i) => contender(module, i, start)));
      expect(answers.sort()).toEqual(['false', 'false', 'false', 'false', 'false', 'true']);
    }, 60_000);
  }
});
