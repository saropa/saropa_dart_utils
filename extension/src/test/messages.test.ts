import { describe, expect, it } from 'vitest';
import { ConfigDeps, ConfigOut, handleConfigMessage, parseConfigMessage } from '../config-screen/config-messages';
import { DEFAULTS, ScannerSettings, sanitizeSettings, readSettings } from '../core/settings';
import { ExecutionDeps, ExecutionOut, handleExecutionMessage, parseExecutionMessage } from '../execution/execution-messages';
import { ExcludeService } from '../exclude/exclude-service';
import { ScannerClient } from '../core/types';
import { idleState } from '../progress/progress-state';
import { ReportController, ReportOut, isSafeRelativePath, parseReportMessage } from '../report/report-messages';
import { DEFAULT_FILTER, buildReport } from '../report/report-model';

function configHarness(): { d: ConfigDeps; out: ConfigOut[]; saved: ScannerSettings[]; globs: () => string[] } {
  let globs = ['**/build/**']; const saved: ScannerSettings[] = []; const out: ConfigOut[] = [];
  const client = { excludeAdd: async () => undefined, excludeRemove: async () => undefined } as unknown as ScannerClient;
  const excludes = new ExcludeService({ get: () => globs, set: async (g) => { globs = g; }, client, root: () => '/w' });
  const d: ConfigDeps = { settings: () => DEFAULTS, saveSettings: async (s) => { saved.push(s); }, excludes,
    files: async () => ({ files: ['lib/a.dart', 'lib/gen/b.dart', 'lib/gen/c.dart'], truncated: false }) };
  return { d, out, saved, globs: () => globs };
}

describe('config messages', () => {
  it('rejects malformed input', async () => {
    const h = configHarness();
    for (const bad of [null, 'x', {}, { type: 'nope' }, { type: 'addExclude' }, { type: 'save' }, { type: 'addExclude', glob: 5 }]) {
      expect(parseConfigMessage(bad)).toBeUndefined();
    }
    await handleConfigMessage({ type: 'bogus' }, h.d, (m) => h.out.push(m));
    expect(h.out[0]).toMatchObject({ type: 'notice', level: 'error' });
  });
  it('ready posts state with per-glob match counts', async () => {
    const h = configHarness(); await handleConfigMessage({ type: 'ready' }, h.d, (m) => h.out.push(m));
    expect(h.out[0]).toMatchObject({ type: 'state', fileCount: 3, excludes: [{ glob: '**/build/**', count: 0 }] });
  });
  it('previews valid and invalid globs', async () => {
    const h = configHarness();
    await handleConfigMessage({ type: 'previewExclude', glob: 'lib/gen/**' }, h.d, (m) => h.out.push(m));
    await handleConfigMessage({ type: 'previewExclude', glob: '**' }, h.d, (m) => h.out.push(m));
    expect(h.out[0]).toMatchObject({ type: 'preview', ok: true, count: 2 });
    expect(h.out[1]).toMatchObject({ type: 'preview', ok: false, count: 0 });
  });
  it('adds/removes excludes and reports errors', async () => {
    const h = configHarness();
    await handleConfigMessage({ type: 'addExclude', glob: 'lib/gen/**' }, h.d, (m) => h.out.push(m));
    expect(h.globs()).toContain('lib/gen/**');
    expect(h.out[0]).toMatchObject({ type: 'state', excludes: [{ glob: '**/build/**' }, { glob: 'lib/gen/**', count: 2 }] });
    await handleConfigMessage({ type: 'addExclude', glob: '/etc' }, h.d, (m) => h.out.push(m));
    expect(h.out[1]).toMatchObject({ type: 'notice', level: 'error' });
    await handleConfigMessage({ type: 'removeExclude', glob: 'lib/gen/**' }, h.d, (m) => h.out.push(m));
    expect(h.globs()).toEqual(['**/build/**']);
  });
  it('save sanitizes untrusted settings', async () => {
    const h = configHarness();
    await handleConfigMessage({ type: 'save', settings: { minConfidence: 9, jobs: -3, safetyLevel: 'unsafe', lowPriorityMode: 'skip',
      lowPriorityGlobs: ['ok/**', '/abs', 5, '**'], scanOnSave: 'yes' } }, h.d, (m) => h.out.push(m));
    expect(h.saved[0]).toMatchObject({ minConfidence: 1, jobs: 0, safetyLevel: 'safe', lowPriorityMode: 'skip', lowPriorityGlobs: ['ok/**'], scanOnSave: true });
  });
});

describe('settings', () => {
  it('reads defaults and falls back on junk', () => {
    expect(readSettings((_k, d) => d)).toEqual(DEFAULTS);
    expect(sanitizeSettings({ maxFiles: 'x', scanOnSaveDebounceMs: 1 }).maxFiles).toBe(DEFAULTS.maxFiles);
    expect(sanitizeSettings({ scanOnSaveDebounceMs: 1 }).scanOnSaveDebounceMs).toBe(100);
  });
});

describe('execution messages', () => {
  const mk = (): { d: ExecutionDeps; calls: string[] } => {
    const calls: string[] = [];
    return { calls, d: { progress: idleState, findings: () => 7, safety: () => 'safe', start: (a) => calls.push(`start ${a}`), cancel: () => calls.push('cancel') } };
  };
  it('validates actions', () => {
    expect(parseExecutionMessage({ type: 'start', action: 'rm -rf' })).toBeUndefined();
    expect(parseExecutionMessage({ type: 'start', action: 'dupes' })).toEqual({ type: 'start', action: 'dupes' });
    expect(parseExecutionMessage(undefined)).toBeUndefined();
  });
  it('dispatches start/cancel and answers with state', () => {
    const { d, calls } = mk(); const out: ExecutionOut[] = [];
    handleExecutionMessage({ type: 'start', action: 'fix' }, d, (m) => out.push(m));
    handleExecutionMessage({ type: 'cancel' }, d, (m) => out.push(m));
    handleExecutionMessage({ type: 'start', action: 'x' }, d, (m) => out.push(m));
    expect(calls).toEqual(['start fix', 'cancel']);
    expect(out[0]).toMatchObject({ type: 'state', findings: 7 });
    expect(out[2]).toMatchObject({ type: 'notice', level: 'error' });
  });
});

describe('report messages', () => {
  it('only allows workspace-relative paths', () => {
    expect(isSafeRelativePath('lib/a.dart')).toBe(true);
    for (const p of ['/etc/passwd', 'C:\\x', '../x', 'a/../../b', '', 'a\0b']) { expect(isSafeRelativePath(p)).toBe(false); }
  });
  it('parses and rejects', () => {
    expect(parseReportMessage({ type: 'open', file: '../x', line: 1 })).toBeUndefined();
    expect(parseReportMessage({ type: 'open', file: 'a.dart', line: -4 })).toEqual({ type: 'open', file: 'a.dart', line: 1, col: 1 });
    expect(parseReportMessage({ type: 'export', format: 'exe' })).toBeUndefined();
    expect(parseReportMessage({ type: 'filter', filter: { severity: 'bad' } })).toBeUndefined();
  });
  it('controller filters, opens and exports', async () => {
    const opened: string[] = []; const filters: unknown[] = []; const out: ReportOut[] = [];
    const c = new ReportController({
      model: async (f) => { filters.push(f); return buildReport([], f, [], []); },
      open: async (f, l, col) => { opened.push(`${f}:${l}:${col}`); },
      export: async (fmt) => `/x.${fmt}`,
    });
    await c.handle({ type: 'filter', filter: { severity: 'warning', includeLowPriority: false } }, (m) => out.push(m));
    expect(filters[0]).toEqual({ severity: 'warning', includeLowPriority: false });
    await c.handle({ type: 'refresh' }, (m) => out.push(m));
    expect(filters[1]).toEqual({ severity: 'warning', includeLowPriority: false });
    await c.handle({ type: 'open', file: 'lib/a.dart', line: 3, col: 2 }, (m) => out.push(m));
    await c.handle({ type: 'open', file: '/etc/passwd', line: 3 }, (m) => out.push(m));
    await c.handle({ type: 'export', format: 'csv' }, (m) => out.push(m));
    expect(opened).toEqual(['lib/a.dart:3:2']);
    expect(out.filter((m) => m.type === 'notice')).toHaveLength(2);
    expect(DEFAULT_FILTER.severity).toBe('all');
  });
});
