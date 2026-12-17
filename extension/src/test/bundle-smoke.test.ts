/**
 * Regression guard: loads the BUNDLED extension (built here with the production esbuild settings) through a minimal
 * `vscode` mock and calls activate(). Source-level vitest cannot see bundle/activation-order bugs such as the
 * temporal-dead-zone crash (`cliLine` read by ProgressReporter's constructor before its `let`), which only the real
 * activation path executes. Real-host coverage lives in test-host/.
 */
import { describe, expect, it, vi } from 'vitest';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import Module from 'module';

/** A permissive stand-in: any property is a callable/constructible proxy; a few members return real values. */
function deep(name: string, overrides: Record<string, unknown> = {}): unknown {
  const target = function () { /* callable */ } as unknown as Record<string, unknown>;
  const handler: ProxyHandler<typeof target> = {
    get: (_t, k) => {
      if (typeof k === 'symbol') { return undefined; }
      if (k in overrides) { return overrides[k]; }
      if (k === 'then') { return undefined; }
      if (k === 'prototype') { return {}; }
      return deep(`${name}.${k}`);
    },
    apply: () => deep(`${name}()`),
    construct: () => deep(`new ${name}`) as object,
  };
  return new Proxy(target, handler);
}

/** Top-level names of the vscode API (esbuild's __toESM interop copies OWN keys of the required module, so they must be enumerable). */
function apiNames(): string[] {
  const dts = fs.readFileSync(require.resolve('@types/vscode/index.d.ts'), 'utf8');
  return [...new Set([...dts.matchAll(/^\s+export (?:class|namespace|enum|function|const|let|abstract class) (\w+)/gm)].map((m) => m[1]))];
}

function mockVscode(trusted: boolean): unknown {
  const config = { get: (_k: string, d: unknown) => d, inspect: () => undefined, update: async () => undefined, has: () => false };
  const root = deep('vscode', {
    __esModule: undefined,
    workspace: deep('workspace', {
      isTrusted: trusted, workspaceFolders: undefined, getConfiguration: () => config,
      findFiles: () => Promise.resolve([]), asRelativePath: (p: unknown) => String(p),
    }),
    window: deep('window', { activeTextEditor: undefined, createOutputChannel: () => deep('output', { appendLine: () => undefined, dispose: () => undefined }) }),
    commands: deep('commands', { executeCommand: () => Promise.resolve(undefined) }),
    extensions: deep('extensions', { getExtension: () => undefined }),
    StatusBarAlignment: { Left: 1, Right: 2 }, ProgressLocation: { Notification: 15 }, TreeItemCollapsibleState: { None: 0, Collapsed: 1, Expanded: 2 },
    DiagnosticSeverity: { Error: 0, Warning: 1, Information: 2, Hint: 3 }, ViewColumn: { One: 1, Beside: -2 },
  }) as Record<string, unknown>;
  const names = apiNames();
  return new Proxy({}, {
    get: (_t, k) => root[k as string],
    ownKeys: () => names,
    getOwnPropertyDescriptor: () => ({ configurable: true, enumerable: true, writable: true, value: undefined }),
  });
}

function memento(): unknown { const m = new Map<string, unknown>(); return { get: (k: string, d?: unknown) => (m.has(k) ? m.get(k) : d), update: async (k: string, v: unknown) => { m.set(k, v); }, keys: () => [...m.keys()] }; }

async function buildBundle(): Promise<string> {
  const esbuild = await import('esbuild');
  const out = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'saropa-bundle-')), 'extension.js');
  await esbuild.build({ entryPoints: [path.resolve(__dirname, '../extension.ts')], bundle: true, format: 'cjs', platform: 'node', outfile: out,
    external: ['vscode'], minify: true, logLevel: 'silent' });
  return out;
}

describe('bundled extension smoke test (mock vscode)', () => {
  for (const trusted of [true, false]) {
    it(`activate() returns the API without throwing (trusted=${trusted})`, async () => {
      const bundle = await buildBundle();
      const vs = mockVscode(trusted);
      const load = (Module as unknown as { _load: (r: string, ...a: unknown[]) => unknown })._load;
      const spy = vi.spyOn(Module as unknown as { _load: typeof load }, '_load').mockImplementation(function (this: unknown, req: string, ...rest: unknown[]) {
        return req === 'vscode' ? vs : load.call(this, req, ...rest);
      });
      try {
        const ctx = { subscriptions: [] as unknown[], workspaceState: memento(), globalState: memento(), extensionPath: path.dirname(bundle),
          globalStorageUri: { fsPath: os.tmpdir() }, extension: { packageJSON: { version: '9.9.9', scannerVersion: '0.1.0' } } };
        // The bundled output under test is CommonJS and must be loaded synchronously through require().
        // eslint-disable-next-line @typescript-eslint/no-require-imports
        const mod = require(bundle) as { activate(c: unknown): { apiVersion: number; getVersion(): string; getSummary(): { total: number } }; deactivate(): void };
        const api = mod.activate(ctx);
        expect(api.apiVersion).toBe(1);
        expect(api.getVersion()).toBe('9.9.9');
        expect(api.getSummary().total).toBe(0);
        expect(ctx.subscriptions.length).toBeGreaterThan(5);
        mod.deactivate();
        expect(fs.existsSync(path.join(process.cwd(), '.saropa', 'scan'))).toBe(false); // no workspace folder: nothing may be written relative to cwd
      } finally { spy.mockRestore(); }
    });
  }
});
