import { describe, expect, it, vi } from 'vitest';
import {
  buildDupesArgs, buildExcludeArgs, buildFixArgs, buildScanArgs, classifyExit, debounce, parseExcludeList, parseFindings,
  parseScanReport, splitCommand,
} from '../core/cli';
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
    expect(a).toEqual(['scan', '/w', '--format', 'json', '--progress', 'jsonl', '--min-confidence', '0.7', '--changed-since', 'HEAD~1']);
    const one = buildScanArgs({ workspaceRoot: '/w', file: '/w/a.dart', minConfidence: 1, exclude: [], changedSince: 'x', noLog: true });
    expect(one).not.toContain('--changed-since');
    expect(one.slice(0, 2)).toEqual(['scan', '/w']); // root stays explicit even for one file
    expect(one.join(' ')).toContain('--files /w/a.dart'); expect(one).toContain('--no-log');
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

describe('cli args for contract v2', () => {
  const o = { workspaceRoot: '/w', minConfidence: 0.5, exclude: ['**/gen/**', 'a.dart'], jobs: 4, lowPriority: 'skip' as const };
  it('passes progress, excludes, jobs, low-priority', () => {
    const a = buildScanArgs(o);
    expect(a).toContain('--progress'); expect(a.join(' ')).toContain('--exclude **/gen/** --exclude a.dart');
    expect(a.join(' ')).toContain('--jobs 4 --low-priority skip');
  });
  it('omits jobs when 0', () => { expect(buildScanArgs({ ...o, jobs: 0 })).not.toContain('--jobs'); });
  it('builds dupes/fix/exclude args', () => {
    expect(buildDupesArgs(o)[0]).toBe('dupes');
    const fx = buildFixArgs({ ...o, safety: 'review', dryRun: true });
    expect(fx.slice(0, 4)).toEqual(['fix', '/w', '--safety', 'review']); expect(fx).toContain('--dry-run');
    expect(fx).not.toContain('--min-confidence'); // fix rejects it (exit 2)
    expect(buildDupesArgs({ ...o, complexityWeight: false, noLog: true })).toEqual(expect.arrayContaining(['--no-complexity-weight', '--no-log']));
    expect(buildDupesArgs(o)).not.toContain('--no-complexity-weight');
    expect(buildExcludeArgs('/w', 'add', 'x/**')).toEqual(['exclude', 'add', 'x/**', '--config', '/w/saropa_scan.yaml']);
    expect(buildExcludeArgs('/w', 'list')).toEqual(['exclude', 'list', '--json', '--config', '/w/saropa_scan.yaml']);
  });
  it('passes provenance options to fix', () => {
    const a = buildFixArgs({ ...o, safety: 'safe', comment: 'full', git: true, commitPer: 'rule' }).join(' ');
    expect(a).toContain('--comment full'); expect(a).toContain('--git --commit-per rule');
    expect(buildFixArgs({ ...o, safety: 'safe', git: false })).toContain('--no-git');
  });
});

describe('exit codes and parsers', () => {
  it('classifies exit codes', () => {
    expect([0, 1].map(classifyExit)).toEqual(['ok', 'ok']);
    expect([130, 143].map(classifyExit)).toEqual(['cancelled', 'cancelled']);
    expect([2, 64, 255].map(classifyExit)).toEqual(['error', 'error', 'error']);
  });
  it('parses exclude list as JSON, falling back to lines and ignoring the empty-list note', () => {
    expect(parseExcludeList('["a/**","b"]\n')).toEqual(['a/**', 'b']);
    expect(parseExcludeList('a/**\nb\n')).toEqual(['a/**', 'b']);
    expect(parseExcludeList('(no excludes in /x/saropa_scan.yaml)')).toEqual([]);
  });
  it('parses the summary of a report', () => {
    const r = parseScanReport(JSON.stringify({ summary: { total: 1, filesScanned: 4, fixable: 1, bySeverity: { info: 1 }, byRule: { r: 1 } }, findings: [f] }));
    expect(r.findings).toHaveLength(1);
    expect(r.summary).toEqual({ total: 1, filesScanned: 4, fixable: 1, bySeverity: { info: 1 }, byRule: { r: 1 } });
    expect(parseScanReport('[]').summary).toBeUndefined();
  });
});

describe('store + mock client', () => {
  it('replaces per file', async () => {
    const client: ScannerClient = {
      scan: async () => ({ findings: parseFindings(JSON.stringify([f])), exitCode: 1, stderr: '' }),
      refreshCatalog: async () => 'ok',
      dupes: async () => ({ findings: [], exitCode: 0, stderr: '' }),
      fix: async () => ({ exitCode: 0, stdout: '', stderr: '' }),
      excludeList: async () => [], excludeAdd: async () => undefined, excludeRemove: async () => undefined, doctor: async () => '{}', explain: async () => '',
    };
    const s = new FindingStore();
    const r = await client.scan({ workspaceRoot: '/w', minConfidence: 0, exclude: [] }, { cancelled: false, onCancel: () => {} });
    s.setAll(r.findings);
    expect(s.count()).toBe(1);
    s.replaceFile('a.dart', []);
    expect(s.count()).toBe(0);
  });
});
