import { describe, expect, it } from 'vitest';
import { toApiFinding } from '../api/scanner-api';
import { Finding } from '../core/types';

const base = { kind: 'replaceable', ruleId: 'string.orEmpty', file: 'lib/a.dart', range: { startLine: 1, startCol: 1, endLine: 1, endCol: 5 }, severity: 'info', message: 'm', snippet: '', hash: '', related: [], confidence: 0.9 } as unknown as Finding;

describe('toApiFinding', () => {
  it('exposes needsUpgrade.minVersion from the CLI object form', () => {
    const f = toApiFinding({ ...base, needsUpgrade: { minVersion: '2.1.0' } } as unknown as Finding);
    expect(f.needsUpgrade).toEqual({ minVersion: '2.1.0' });
  });
  it('omits needsUpgrade and root when unknown', () => {
    const f = toApiFinding(base);
    expect(f.needsUpgrade).toBeUndefined();
    expect(f.root).toBeUndefined();
  });
  it('carries the scanned root for multi-root consumers', () => {
    expect(toApiFinding(base, '/work/app').root).toBe('/work/app');
  });
});
