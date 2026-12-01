/** Config screen message protocol and pure handler (untrusted webview input is validated here). */
import { ScannerSettings, sanitizeSettings } from '../core/settings';
import { ExcludeService } from '../exclude/exclude-service';
import { countMatches, validateGlob } from '../exclude/exclude-glob';

export type ConfigIn =
  | { type: 'ready' }
  | { type: 'save'; settings: Record<string, unknown> }
  | { type: 'addExclude'; glob: string }
  | { type: 'removeExclude'; glob: string }
  | { type: 'previewExclude'; glob: string };

export type ConfigOut =
  | { type: 'state'; settings: ScannerSettings; excludes: { glob: string; count: number }[]; fileCount: number; truncated: boolean }
  | { type: 'preview'; glob: string; ok: boolean; error?: string; count: number }
  | { type: 'notice'; level: 'info' | 'warn' | 'error'; text: string };

export interface ConfigDeps {
  settings(): ScannerSettings;
  saveSettings(s: ScannerSettings): Promise<void>;
  excludes: ExcludeService;
  files(): Promise<{ files: string[]; truncated: boolean }>;
}

/** Narrow an unknown message to ConfigIn, or undefined when malformed. */
export function parseConfigMessage(m: unknown): ConfigIn | undefined {
  if (!m || typeof m !== 'object') { return undefined; }
  const o = m as Record<string, unknown>;
  switch (o.type) {
    case 'ready': return { type: 'ready' };
    case 'save': return o.settings && typeof o.settings === 'object' ? { type: 'save', settings: o.settings as Record<string, unknown> } : undefined;
    case 'addExclude': case 'removeExclude': case 'previewExclude':
      return typeof o.glob === 'string' && o.glob.length <= 1000 ? { type: o.type, glob: o.glob } : undefined;
    default: return undefined;
  }
}

async function stateMessage(d: ConfigDeps): Promise<ConfigOut> {
  const { files, truncated } = await d.files();
  const excludes = d.excludes.list().map((glob) => ({ glob, count: countMatches(glob, files) }));
  return { type: 'state', settings: d.settings(), excludes, fileCount: files.length, truncated };
}

export async function handleConfigMessage(raw: unknown, d: ConfigDeps, post: (m: ConfigOut) => void): Promise<void> {
  const msg = parseConfigMessage(raw);
  if (!msg) { post({ type: 'notice', level: 'error', text: 'Ignored malformed message.' }); return; }
  switch (msg.type) {
    case 'ready':
      post(await stateMessage(d)); return;
    case 'save': {
      await d.saveSettings(sanitizeSettings(msg.settings, d.settings()));
      post({ type: 'notice', level: 'info', text: 'Settings saved.' });
      post(await stateMessage(d)); return;
    }
    case 'previewExclude': {
      const v = validateGlob(msg.glob);
      const { files } = v.ok ? await d.files() : { files: [] };
      post({ type: 'preview', glob: msg.glob, ok: v.ok, error: v.error, count: countMatches(msg.glob, files) }); return;
    }
    case 'addExclude': case 'removeExclude': {
      const r = msg.type === 'addExclude' ? await d.excludes.add(msg.glob) : await d.excludes.remove(msg.glob);
      if (!r.ok) { post({ type: 'notice', level: 'error', text: r.error ?? 'Failed.' }); return; }
      if (r.warning) { post({ type: 'notice', level: 'warn', text: r.warning }); }
      post(await stateMessage(d)); return;
    }
  }
}
