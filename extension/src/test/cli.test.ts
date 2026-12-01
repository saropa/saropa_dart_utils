import { describe, expect, it, vi } from 'vitest';
import { buildScanArgs, debounce, parseFindings, splitCommand } from '../core/cli';
import { FindingStore } from '../core/store';
import { ScannerClient } from '../core/types';

const f = { kind: 'replaceable', ruleId: 'r', file: 'a.dart', message: 'm', severity: 'info',
  range: { startLine: 1, startCol: 1, endLine: 1, endCol: 2 } };

describe('cli helpers', () => {
  it('splits quoted commands', () => {
    expect(splitCommand('dart run "my pkg:scan"')).toEqual(['dart', 'run', 'my pkg:scan']);
  });
  it('builds args', () => {
    const a = buildScanArgs({ workspaceRoot: '/w', minConfidence: 0.7, exclude: [], changedSince: 'HEAD~1' });
    expect(a).toEqual(['scan', '/w', '--format', 'json', '--min-confidence', '0.7', '--changed-since', 'HEAD~1']);
    expect(buildScanArgs({ workspaceRoot: '/w', file: 'a.dart', minConfidence: 1, exclude: [], changedSince: 'x' })).not.toContain('--changed-since');
  });
  it('parses array, object, json-lines, noise', () => {
    expect(parseFindings(JSON.stringify([f]))).toHaveLength(1);
    expect(parseFindings(JSON.stringify({ findings: [f, { bad: 1 }] }))).toHaveLength(1);
    expect(parseFindings(`Resolving...\n${JSON.stringify(f)}\n${JSON.stringify(f)}\n`)).toHaveLength(2);
    expect(parseFindings('')).toEqual([]);
  });
  it('debounces', () => {
    vi.useFakeTimers();
    const fn = vi.fn();
    const d = debounce(fn, 100);
    d(1); d(2); vi.advanceTimersByTime(150);
    expect(fn).toHaveBeenCalledTimes(1);
    expect(fn).toHaveBeenCalledWith(2);
    vi.useRealTimers();
  });
});

describe('store + mock client', () => {
  it('replaces per file', async () => {
    const client: ScannerClient = {
      scan: async () => ({ findings: parseFindings(JSON.stringify([f])), exitCode: 1, stderr: '' }),
      refreshCatalog: async () => 'ok',
    };
    const s = new FindingStore();
    const r = await client.scan({ workspaceRoot: '/w', minConfidence: 0, exclude: [] }, { cancelled: false, onCancel: () => {} });
    s.setAll(r.findings);
    expect(s.count()).toBe(1);
    s.replaceFile('a.dart', []);
    expect(s.count()).toBe(0);
  });
});
