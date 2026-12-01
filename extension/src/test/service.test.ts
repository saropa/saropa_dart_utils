import { describe, expect, it } from 'vitest';
import { DEFAULTS } from '../core/settings';
import { FindingStore } from '../core/store';
import { CancelToken, Finding, ProgressSink, ScannerClient } from '../core/types';
import { ScanService } from '../scan/scan-service';
import { capList, throttle, underMemoryPressure } from '../scan/safeguards';
import { ProgressState } from '../progress/progress-state';
import { buildShell, escapeHtml } from '../webview/html-utils';
import { buildWebviewCsp, getNonce } from '../webview/webview-csp';
import { buildConfigHtml } from '../config-screen/config-html';
import { buildExecutionHtml } from '../execution/execution-html';
import { buildReportHtml } from '../report/report-html';

const R = { startLine: 1, startCol: 1, endLine: 1, endCol: 2 };
const fnd = (file: string): Finding => ({ kind: 'replaceable', ruleId: 'r', file, range: R, severity: 'info', message: 'm', confidence: 0.9 });

function client(impl: (t: CancelToken, on?: ProgressSink) => Promise<Finding[]>, seen: unknown[] = []): ScannerClient {
  const res = async (o: unknown, t: CancelToken, on?: ProgressSink) => { seen.push(o); return { findings: await impl(t, on), exitCode: 1, stderr: '' }; };
  return { scan: res, dupes: res, fix: async () => ({ exitCode: 0, stdout: '', stderr: '' }), refreshCatalog: async () => '',
    excludeList: async () => [], excludeAdd: async () => undefined, excludeRemove: async () => undefined };
}
const mkService = (c: ScannerClient, store = new FindingStore()): ScanService =>
  new ScanService({ client: c, store, root: () => '/w', settings: () => ({ ...DEFAULTS, jobs: 3 }), excludes: () => ['x/**'], log: () => undefined });

describe('ScanService', () => {
  it('runs, streams progress, stores findings and passes options', async () => {
    const seen: { jobs?: number; exclude: string[]; lowPriority?: string }[] = [];
    const states: ProgressState[] = [];
    const store = new FindingStore();
    const s = mkService(client(async (_t, on) => {
      on?.({ event: 'start', phases: ['scan'], files: 2 });
      on?.({ event: 'progress', phase: 'scan', done: 1, total: 2, file: 'a.dart', cached: 1 });
      return [fnd('a.dart')];
    }, seen), store);
    s.onDidChange((x) => states.push(x));
    await s.run('scan');
    expect(store.count()).toBe(1);
    expect(seen[0]).toMatchObject({ jobs: 3, exclude: ['x/**'], lowPriority: 'low' });
    expect(states.some((x) => x.phase === 'scan' && x.done === 1 && x.file === 'a.dart')).toBe(true);
    expect(s.progress).toMatchObject({ running: false, phase: 'done' });
  });
  it('cancels the previous run and discards its results', async () => {
    const store = new FindingStore();
    let n = 0;
    const s = mkService(client((t) => new Promise((resolve) => {
      const id = ++n;
      const done = (): void => resolve(id === 1 ? [fnd('old.dart')] : [fnd('new.dart')]);
      if (id === 1) { t.onCancel(done); } else { done(); }
    })), store);
    const first = s.run('scan');
    await s.run('scan');
    await first;
    expect(store.files()).toEqual(['new.dart']);
  });
  it('cancel() marks cancelled and keeps the store untouched', async () => {
    const store = new FindingStore();
    const s = mkService(client((t) => new Promise((resolve) => { t.onCancel(() => resolve([fnd('a.dart')])); })), store);
    const p = s.run('scan');
    s.cancel();
    await p;
    expect(s.progress).toMatchObject({ running: false, cancelled: true });
    expect(store.count()).toBe(0);
  });
  it('captures errors and reports workspaceBusy only for workspace runs', async () => {
    const s = mkService(client(async () => { throw new Error('boom'); }));
    await s.run('scan', 'a.dart');
    expect(s.progress.error).toBe('boom');
    let busy = false;
    const s2 = mkService(client(async () => { busy = s2.workspaceBusy; return []; }));
    await s2.run('scan');
    expect(busy).toBe(true);
    expect(s2.workspaceBusy).toBe(false);
  });
  it('replaces one file for incremental scans', async () => {
    const store = new FindingStore(); store.setAll([fnd('a.dart'), fnd('b.dart')]);
    await mkService(client(async () => []), store).run('scan', 'a.dart');
    expect(store.files()).toEqual(['b.dart']);
  });
});

describe('safeguards', () => {
  it('memory guard and cap', () => {
    expect(underMemoryPressure(100 * 1024 * 1024, 256)).toBe(true);
    expect(underMemoryPressure(1, 0)).toBe(false);
    expect(capList([1, 2, 3], 2)).toEqual({ items: [1, 2], total: 3, truncated: true });
    expect(capList([1], 2).truncated).toBe(false);
  });
  it('throttle delivers leading and trailing call', async () => {
    const calls: number[] = []; const t = throttle((n: number) => calls.push(n), 30);
    t(1); t(2); t(3);
    expect(calls).toEqual([1]);
    await new Promise((r) => setTimeout(r, 60));
    expect(calls).toEqual([1, 3]);
  });
});

describe('webview HTML', () => {
  it('nonce is random base64 and CSP is strict', () => {
    const a = getNonce(); const b = getNonce();
    expect(a).not.toBe(b); expect(Buffer.from(a, 'base64')).toHaveLength(16);
    const csp = buildWebviewCsp('N', 'vscode-resource:');
    expect(csp).toContain("default-src 'none'"); expect(csp).toContain("script-src 'nonce-N'");
    expect(csp).not.toContain('unsafe-inline');
  });
  it('escapes', () => { expect(escapeHtml('<a href="x">&\'')).toBe('&lt;a href=&quot;x&quot;&gt;&amp;&#39;'); });
  it.each([['config', buildConfigHtml], ['execution', buildExecutionHtml], ['report', buildReportHtml]])('%s screen is CSP-safe and themed', (_n, build) => {
    const html = build('NONCE123', 'vscode-webview:');
    expect(html).toContain('Content-Security-Policy');
    expect(html).toContain('<script nonce="NONCE123">');
    expect(html).toContain('<style nonce="NONCE123">');
    expect(html).not.toMatch(/\son[a-z]+=/i);
    expect(html.replaceAll('http://www.w3.org/2000/svg', '')).not.toMatch(/https?:\/\//);
    expect(html).not.toMatch(/#[0-9a-fA-F]{6}\b/);
    expect(html).toContain('var(--vscode-');
    expect(html).toContain('acquireVsCodeApi');
  });
  it('shell escapes the title', () => {
    expect(buildShell({ title: '<x>', nonce: 'n', cspSource: 's', css: '', body: '', script: '' })).toContain('<title>&lt;x&gt;</title>');
  });
});
