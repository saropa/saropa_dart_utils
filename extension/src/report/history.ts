/** Adoption trend from `.saropa_scan/history/*.json` (pure parsing + async fs reader; never blocks the host). */
import * as fs from 'fs/promises';
import * as path from 'path';
import { MAX_JSON_BYTES } from '../core/safe-path';
import { TrendPoint } from './report-model';

const MAX_HISTORY_FILES = 30;

/** Turn one history file's JSON into a point; tolerates the CLI shape (summary) and the extension shape (findings). */
export function parseHistoryEntry(name: string, json: unknown): TrendPoint | undefined {
  if (!json || typeof json !== 'object') { return undefined; }
  const o = json as Record<string, unknown>;
  const list = Array.isArray(json) ? json : Array.isArray(o.findings) ? o.findings : undefined;
  const summary = (o.summary && typeof o.summary === 'object' ? o.summary : undefined) as Record<string, unknown> | undefined;
  const kinds = (summary?.byKind && typeof summary.byKind === 'object' ? summary.byKind : {}) as Record<string, unknown>;
  const n = (v: unknown): number => (typeof v === 'number' ? v : 0);
  const total = typeof summary?.total === 'number' ? summary.total : list?.length;
  if (total === undefined) { return undefined; }
  const kindCount = (pred: (k: string) => boolean): number => {
    if (list) { return list.filter((f) => pred(String((f as { kind?: unknown })?.kind ?? ''))).length; }
    return Object.entries(kinds).filter(([k]) => pred(k)).reduce((a, [, v]) => a + n(v), 0);
  };
  const t = typeof o.timestamp === 'string' ? o.timestamp : name.replace(/\.json$/, '');
  return { t, total, replaceable: kindCount((k) => k === 'replaceable'), duplicate: kindCount((k) => k.includes('duplicate')) };
}

async function readEntry(dir: string, name: string): Promise<TrendPoint | undefined> {
  try {
    const file = path.join(dir, name);
    const st = await fs.lstat(file);
    if (!st.isFile() || st.size > MAX_JSON_BYTES) { return undefined; }
    return parseHistoryEntry(name, JSON.parse(await fs.readFile(file, 'utf8')));
  } catch { return undefined; }
}

export async function readTrend(root: string): Promise<TrendPoint[]> {
  const dir = path.join(root, '.saropa_scan', 'history');
  try {
    const names = (await fs.readdir(dir)).filter((n) => n.endsWith('.json')).sort().slice(-MAX_HISTORY_FILES);
    const out: TrendPoint[] = [];
    for (const n of names) {
      const p = await readEntry(dir, n);
      if (p) { out.push(p); }
    }
    return out;
  } catch { return []; }
}
