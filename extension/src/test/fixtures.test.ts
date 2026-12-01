/** Parses real CLI output captured from tool/scanner/demo (fixtures/) with the extension's own parsers. */
import { readFileSync } from 'node:fs';
import * as path from 'node:path';
import { describe, expect, it } from 'vitest';
import { parseExcludeList, parseScanReport } from '../core/cli';
import { formatDoctor, parseDoctor } from '../core/doctor';
import { ProgressEvent, ProgressLineBuffer } from '../progress/progress-events';
import { idleState, reduceProgress } from '../progress/progress-state';

const read = (n: string): string => readFileSync(path.join(__dirname, 'fixtures', n), 'utf8');
const events = (n: string): ProgressEvent[] => {
  const out: ProgressEvent[] = []; const noise: string[] = [];
  const b = new ProgressLineBuffer((e) => out.push(e), (l) => noise.push(l));
  b.push(read(n)); b.end();
  expect(noise).toEqual([]); // every real stderr line is a recognised event
  return out;
};

describe('real scan report', () => {
  const r = parseScanReport(read('scan.json'));
  it('parses every finding and the summary exactly', () => {
    expect(r.findings).toHaveLength(39);
    expect(r.summary).toMatchObject({ total: 39, filesScanned: 15, fixable: 39, bySeverity: { info: 39 } });
    expect(r.summary?.byRule['iterable.none']).toBe(2);
    const sum = Object.values(r.summary?.byRule ?? {}).reduce((a, b) => a + b, 0);
    expect(sum).toBe(r.summary?.total);
  });
  it('keeps fixes with edits and imports', () => {
    const f = r.findings.find((x) => x.ruleId === 'iterable.none');
    expect(f?.fix?.safety).toBe('safe');
    expect(f?.fix?.addImports?.[0]).toContain('saropa_dart_utils');
    expect(f?.confidence).toBe(0.9);
  });
});

describe('real dupes report', () => {
  const r = parseScanReport(read('dupes.json'));
  it('parses clusters with null fix and related locations', () => {
    expect(r.findings.length).toBe(r.summary?.total);
    expect(r.findings.every((f) => f.kind === 'duplicate' && f.fix === null)).toBe(true);
    expect(r.findings[0].related?.length).toBeGreaterThan(0);
  });
});

describe('real progress streams', () => {
  it('scan: start, progress, done with hidden count', () => {
    const ev = events('scan-default.progress.jsonl');
    expect(ev[0]).toMatchObject({ event: 'start', phases: ['discover', 'scan'] });
    const done = ev[ev.length - 1];
    expect(done).toMatchObject({ event: 'done', summary: { findings: 39, hidden: 5, exitCode: 1 } });
    const s = ev.reduce(reduceProgress, idleState());
    expect(s).toMatchObject({ running: false, phase: 'done' });
    expect(s.summary?.hidden).toBe(5);
  });
  it('dupes and fix streams parse (clones/apply phases)', () => {
    expect(events('dupes.progress.jsonl').some((e) => e.event === 'progress' && e.phase === 'clones')).toBe(true);
    const fix = events('fix.progress.jsonl');
    expect(fix[0]).toMatchObject({ event: 'start', phases: ['discover', 'scan', 'apply'] });
    expect(fix[fix.length - 1]).toMatchObject({ event: 'done', summary: { dryRun: true } });
  });
});

describe('real doctor / exclude output', () => {
  it('parses and formats the doctor report', () => {
    const d = parseDoctor(read('doctor.json'));
    expect(d).toMatchObject({ ok: true, blockers: 0 });
    expect(d?.checks.map((c) => c.id)).toEqual(expect.arrayContaining(['sdk', 'catalog', 'config', 'cache']));
    const text = formatDoctor(d!);
    expect(text).toContain('[warn] sdk:'); expect(text).toContain('fix: run `dart pub get`');
    expect(parseDoctor('not json')).toBeUndefined();
  });
  it('parses exclude list --json', () => {
    expect(parseExcludeList(read('exclude-list.json'))).toEqual(['lib/generated/**']);
  });
});
