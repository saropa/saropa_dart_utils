import { describe, expect, it } from 'vitest';
import { Finding } from '../core/types';
import { exportReport } from '../report/report-export';
import { parseHistoryEntry } from '../report/history';
import { DEFAULT_FILTER, buildReport, folderOf } from '../report/report-model';

const R = { startLine: 4, startCol: 1, endLine: 4, endCol: 9 };
const f = (o: Partial<Finding>): Finding => ({ kind: 'replaceable', ruleId: 'r1', file: 'lib/src/a.dart', range: R, severity: 'info', message: 'm', ...o });
const data: Finding[] = [
  f({}), f({ file: 'lib/src/b.dart', severity: 'warning' }), f({ file: 'test/x_test.dart', ruleId: 'r2' }),
  f({ kind: 'duplicate', ruleId: 'dup', hash: 'H1', file: 'lib/c.dart', message: 'repeated null check', fix: { safety: 'review', edits: [{ file: 'lib/c.dart', range: R, newText: 'x.isNullOrEmpty' }], addImports: ['package:u/u.dart'] }, related: [{ file: 'lib/d.dart', range: R }] }),
];

describe('report model', () => {
  it('summarises and groups', () => {
    const m = buildReport(data, DEFAULT_FILTER, ['**/test/**', '**/*_test.dart'], []);
    expect(m.summary).toMatchObject({ total: 4, files: 4, fixable: 1, lowPriority: 1, warnings: 1, infos: 3, clusters: 1 });
    expect(m.byRule[0]).toEqual({ key: 'r1', count: 2 });
    expect(m.byFolder.map((g) => g.key)).toContain('lib/src');
    expect(m.byKind).toEqual([{ key: 'replaceable', count: 3 }, { key: 'duplicate', count: 1 }]);
    expect(m.clusters[0]).toMatchObject({ count: 1, suggestedUtil: 'x.isNullOrEmpty', importUri: 'package:u/u.dart' });
    expect(m.clusters[0].occurrences.map((o) => o.file)).toEqual(['lib/c.dart', 'lib/d.dart']);
  });
  it('filters by severity and low-priority', () => {
    expect(buildReport(data, { severity: 'warning', includeLowPriority: true }, [], []).summary.total).toBe(1);
    const m = buildReport(data, { severity: 'all', includeLowPriority: false }, ['**/test/**'], []);
    expect(m.summary.total).toBe(3);
    expect(m.rows.every((r) => !r.low)).toBe(true);
  });
  it('caps rows', () => {
    const many = Array.from({ length: 1500 }, (_, i) => f({ file: `lib/f${i}.dart` }));
    const m = buildReport(many, DEFAULT_FILTER, [], []);
    expect(m.rows).toHaveLength(1000); expect(m.rowsTruncated).toBe(true); expect(m.summary.total).toBe(1500);
  });
  it('folderOf', () => {
    expect(folderOf('a.dart')).toBe('.'); expect(folderOf('lib/a.dart')).toBe('lib'); expect(folderOf('lib/src/x/a.dart')).toBe('lib/src');
  });
});

describe('history + export', () => {
  it('parses extension and CLI history shapes', () => {
    expect(parseHistoryEntry('x.json', { timestamp: 'T', findings: data })).toEqual({ t: 'T', total: 4, replaceable: 3, duplicate: 1 });
    expect(parseHistoryEntry('2026-01-01.json', { summary: { total: 9, byKind: { replaceable: 6, 'near-duplicate': 3 } } }))
      .toEqual({ t: '2026-01-01', total: 9, replaceable: 6, duplicate: 3 });
    expect(parseHistoryEntry('x.json', 5)).toBeUndefined();
    expect(parseHistoryEntry('x.json', {})).toBeUndefined();
  });
  it('exports csv safely and md/json', () => {
    const m = buildReport([f({ message: '=HYPERLINK("x"),y' })], DEFAULT_FILTER, [], []);
    const csv = exportReport('csv', m);
    expect(csv.split('\n')[1]).toContain(`"'=HYPERLINK(""x""),y"`);
    expect(exportReport('md', m)).toContain('# Saropa Scanner report');
    expect(JSON.parse(exportReport('json', m)).summary.total).toBe(1);
  });
});
