import { describe, expect, it } from 'vitest';
import { SCANNER_API_VERSION } from '../api/api-types';
import { createScannerApi } from '../api/scanner-api';
import { DEFAULTS } from '../core/settings';
import { FindingStore } from '../core/store';
import { Finding, ScannerClient } from '../core/types';
import { buildGroups, isGroupMode } from '../diagnostics/group-by';
import { ScanService } from '../scan/scan-service';

const R = { startLine: 2, startCol: 3, endLine: 2, endCol: 9 };
const f = (o: Partial<Finding>): Finding => ({ kind: 'replaceable', ruleId: 'r1', file: 'lib/a.dart', range: R, severity: 'info', message: 'm', ...o });
const sample = [
  f({}), f({ file: 'lib/b.dart', severity: 'warning', fix: { safety: 'safe', edits: [] } }),
  f({ kind: 'duplicate', ruleId: 'clone.duplicate', file: 'test/x_test.dart', hash: 'abcdef123456' }),
  f({ kind: 'duplicate', ruleId: 'clone.duplicate', file: 'lib/c/d.dart', hash: 'abcdef123456' }),
];

function service(store: FindingStore, outcome: 'ok' | 'fail'): ScanService {
  const res = async (): Promise<{ findings: Finding[]; exitCode: number; stderr: string }> => {
    if (outcome === 'fail') { throw new Error('boom'); }
    return { findings: sample, exitCode: 1, stderr: '' };
  };
  const client: ScannerClient = { scan: res, dupes: res, fix: async () => ({ exitCode: 0, stdout: '', stderr: '' }), refreshCatalog: async () => '',
    excludeList: async () => [], excludeAdd: async () => undefined, excludeRemove: async () => undefined, doctor: async () => '{}', explain: async () => '' };
  return new ScanService({ client, store, root: () => '/w', settings: () => DEFAULTS, excludes: () => [], log: () => undefined });
}

describe('ScannerApi', () => {
  it('is versioned, immutable plain data, filterable', async () => {
    const store = new FindingStore(); const svc = service(store, 'ok');
    const api = createScannerApi({ store, service: svc, version: '0.1.0', onDidChange: (() => ({ dispose: () => undefined })) as never });
    expect(api.apiVersion).toBe(SCANNER_API_VERSION);
    expect(api.apiVersion).toBe(1);
    expect(api.getVersion()).toBe('0.1.0');
    expect(await api.runScan()).toBe(true);
    const all = api.getFindings();
    expect(all).toHaveLength(4);
    expect(all[0]).toMatchObject({ id: 'r1|lib/a.dart|2:3', file: 'lib/a.dart', line: 2, column: 3, fixable: false });
    expect(() => { (all[0] as { file: string }).file = 'x'; }).toThrow();
    expect(api.getFindings({ fixableOnly: true })).toHaveLength(1);
    expect(api.getFindings({ file: 'lib/a.dart' })).toHaveLength(1);
    expect(api.getFindings({ kind: 'duplicate' }).every((x) => x.clusterId === 'abcdef123456')).toBe(true);
    expect(api.getSummary()).toEqual({ total: 4, files: 4, fixable: 1, warnings: 1, infos: 3, clusters: 1, running: false });
    expect(Object.isFrozen(api)).toBe(true);
    expect('service' in api).toBe(false);
  });
  it('runScan resolves false on failure', async () => {
    const store = new FindingStore();
    const api = createScannerApi({ store, service: service(store, 'fail'), version: '0', onDidChange: (() => ({ dispose: () => undefined })) as never });
    expect(await api.runScan({ file: 'lib/a.dart' })).toBe(false);
  });
});

describe('tree grouping', () => {
  it('groups by rule, folder, kind and cluster', () => {
    expect(buildGroups(sample, 'rule').map((g) => [g.label, g.items.length])).toEqual([['clone.duplicate', 2], ['r1', 2]]);
    expect(buildGroups(sample, 'folder').map((g) => g.label).sort()).toEqual(['lib', 'lib/c', 'test'].sort());
    expect(buildGroups(sample, 'kind').map((g) => [g.label, g.items.length])).toEqual([['duplicate', 2], ['replaceable', 2]]);
    const c = buildGroups(sample, 'cluster');
    expect(c).toHaveLength(1);
    expect(c[0]).toMatchObject({ label: 'Cluster abcdef12', cluster: true });
    expect(c[0].items).toHaveLength(2);
  });
  it('validates stored modes', () => {
    expect(isGroupMode('folder')).toBe(true);
    expect(isGroupMode('bogus')).toBe(false);
    expect(isGroupMode(undefined)).toBe(false);
  });
});
