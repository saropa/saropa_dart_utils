/**
 * Runs the REAL compiled CLI against tool/scanner/demo. Skipped unless SAROPA_SCAN_BIN points at the binary:
 *   dart compile exe tool/scanner/bin/saropa_scan.dart -o /tmp/saropa_scan && SAROPA_SCAN_BIN=/tmp/saropa_scan npm test
 * The demo is copied to a temp dir first so the CLI's .saropa_scan/ and yaml edits never touch the repository.
 */
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { Token } from '../core/cancel-token';
import { parseDoctor } from '../core/doctor';
import { CATALOG_BUILT_IN, CliScannerClient } from '../core/scanner-client';
import { ProgressEvent } from '../progress/progress-events';

const BIN = process.env.SAROPA_SCAN_BIN;
const DEMO = path.join(__dirname, '../../../tool/scanner/demo');
const opts = (root: string) => ({ workspaceRoot: root, minConfidence: 0.5, exclude: [] as string[], lowPriority: 'low' as const });

describe.skipIf(!BIN || !fs.existsSync(BIN ?? ''))('real saropa_scan binary', () => {
  let root = '';
  const client = new CliScannerClient(() => ({ command: BIN ?? '', scannerPath: '' }));
  beforeAll(() => { root = fs.mkdtempSync(path.join(os.tmpdir(), 'saropa-demo-')); fs.cpSync(DEMO, root, { recursive: true }); });
  afterAll(() => { if (root) { fs.rmSync(root, { recursive: true, force: true }); } });

  // Regression: a compiled scanner has no library source tree, which used to surface as a failed "Refresh Catalog".
  it('refreshCatalog: a compiled scanner reports its built-in catalog instead of failing', async () => {
    const out = await client.refreshCatalog(root, new Token());
    expect(out.startsWith(CATALOG_BUILT_IN)).toBe(true);
    expect(out).toContain('matchable rules');
  });

  it('scan: exit 1 is success-with-findings, summary and progress parse', async () => {
    const ev: ProgressEvent[] = [];
    const r = await client.scan(opts(root), new Token(), (e) => ev.push(e));
    expect(r.exitCode).toBe(1);
    expect(r.findings.length).toBeGreaterThan(0);
    expect(r.summary?.total).toBe(r.findings.length);
    expect(r.summary?.filesScanned).toBeGreaterThan(0);
    // Polite mode adds --lock wait, so governor lock/throttle events may precede 'start'.
    expect(ev.find((e) => e.event !== 'lock' && e.event !== 'throttle')?.event).toBe('start'); expect(ev[ev.length - 1].event).toBe('done');
    expect(r.hidden).toBe(0); // an explicit --min-confidence replaces the hidden-below-0.5 default
  });
  it('scan with a higher threshold returns fewer findings', async () => {
    const all = await client.scan({ ...opts(root), minConfidence: 0 }, new Token());
    const high = await client.scan({ ...opts(root), minConfidence: 0.9 }, new Token());
    expect(high.findings.length).toBeLessThan(all.findings.length);
    expect(high.findings.every((f) => (f.confidence ?? 1) >= 0.9)).toBe(true);
  });
  it('scan of a single file uses --files and leaves the project log alone', async () => {
    const r = await client.scan({ ...opts(root), file: 'lib/collections/list_tools.dart', noLog: true }, new Token());
    expect(r.summary?.filesScanned).toBe(1);
    expect(new Set(r.findings.map((f) => f.file))).toEqual(new Set(['lib/collections/list_tools.dart']));
  });
  it('dupes: clusters have no fix; weights flag is accepted', async () => {
    const r = await client.dupes({ ...opts(root), complexityWeight: false, noLog: true }, new Token());
    expect(r.findings.length).toBeGreaterThan(0);
    expect(r.findings.every((f) => f.kind === 'duplicate' && !f.fix)).toBe(true);
  });
  it('fix --dry-run changes nothing and reports the dry run', async () => {
    const before = fs.readFileSync(path.join(root, 'example/main.dart'), 'utf8');
    const ev: ProgressEvent[] = [];
    const r = await client.fix({ ...opts(root), safety: 'safe', dryRun: true, comment: 'brief', git: false }, new Token(), (e) => ev.push(e));
    expect(r.stdout).toContain('+++ b/');
    expect(r.summary).toMatchObject({ dryRun: true });
    expect(fs.readFileSync(path.join(root, 'example/main.dart'), 'utf8')).toBe(before);
  });
  it('exclude add / list --json / remove round-trip, remove of a missing glob is tolerated', async () => {
    expect(await client.excludeList(root, new Token())).toEqual([]);
    await client.excludeAdd(root, 'lib/generated/**', new Token());
    expect(await client.excludeList(root, new Token())).toEqual(['lib/generated/**']);
    await client.excludeRemove(root, 'lib/generated/**', new Token());
    await expect(client.excludeRemove(root, 'lib/generated/**', new Token())).resolves.toBeUndefined();
    expect(await client.excludeList(root, new Token())).toEqual([]);
  });
  it('doctor --json and explain', async () => {
    const d = parseDoctor(await client.doctor(root, new Token()));
    expect(d?.checks.length).toBeGreaterThan(3);
    const text = await client.explain(root, 'example/main.dart:9', new Token());
    expect(text).toContain('rule iterable.none');
    // exit 2 surfaces as a rejection carrying the CLI's message
    await expect(client.explain(root, 'nonexistent.rule', new Token())).rejects.toThrow(/Unknown rule/);
  });
});
