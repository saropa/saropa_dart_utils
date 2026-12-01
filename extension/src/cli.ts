import { ScanOptions } from './types';

export function splitCommand(cmd: string): string[] {
  const out: string[] = [];
  const re = /"([^"]*)"|'([^']*)'|(\S+)/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(cmd)) !== null) out.push(m[1] ?? m[2] ?? m[3]);
  return out;
}

/** Args following the configured base command. */
export function buildScanArgs(o: ScanOptions): string[] {
  const args = ['scan', o.file ?? o.workspaceRoot, '--format', 'json', '--min-confidence', String(o.minConfidence)];
  if (o.changedSince && !o.file) args.push('--changed-since', o.changedSince);
  return args;
}

/** Parse CLI JSON output: a JSON array, {findings:[]}, or JSON-lines. Tolerates leading log noise. */
export function parseFindings(stdout: string): import('./types').Finding[] {
  const t = stdout.trim();
  if (!t) return [];
  const pick = (v: unknown): import('./types').Finding[] => {
    if (Array.isArray(v)) return v.filter(isFinding);
    if (v && typeof v === 'object' && Array.isArray((v as { findings?: unknown }).findings)) {
      return ((v as { findings: unknown[] }).findings).filter(isFinding);
    }
    return isFinding(v) ? [v] : [];
  };
  try { return pick(JSON.parse(t)); } catch { /* fall through to JSON lines */ }
  const out: import('./types').Finding[] = [];
  for (const line of t.split(/\r?\n/)) {
    const s = line.trim();
    if (!s.startsWith('{') && !s.startsWith('[')) continue;
    try { out.push(...pick(JSON.parse(s))); } catch { /* ignore noise */ }
  }
  return out;
}

export function isFinding(v: unknown): v is import('./types').Finding {
  if (!v || typeof v !== 'object') return false;
  const o = v as Record<string, unknown>;
  const r = o.range as Record<string, unknown> | undefined;
  return typeof o.ruleId === 'string' && typeof o.file === 'string' && typeof o.message === 'string' &&
    !!r && typeof r.startLine === 'number' && typeof r.startCol === 'number' &&
    typeof r.endLine === 'number' && typeof r.endCol === 'number';
}

export function debounce<A extends unknown[]>(fn: (...a: A) => void, ms: number): ((...a: A) => void) & { cancel(): void } {
  let t: ReturnType<typeof setTimeout> | undefined;
  const d = (...a: A): void => { if (t) clearTimeout(t); t = setTimeout(() => { t = undefined; fn(...a); }, ms); };
  d.cancel = (): void => { if (t) clearTimeout(t); t = undefined; };
  return d;
}
