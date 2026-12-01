/** Pure CLI helpers: command splitting, argument builders, output parsing, debounce. */
import { isSafeRelativePath } from './safe-path';
import { Finding, FixOptions, ScanOptions } from './types';

export function splitCommand(cmd: string): string[] {
  const out: string[] = [];
  const re = /"([^"]*)"|'([^']*)'|(\S+)/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(cmd)) !== null) {out.push(m[1] ?? m[2] ?? m[3]);}
  return out;
}

/** Flags shared by scan/dupes/fix: progress protocol, excludes, jobs, low-priority mode. */
export function commonArgs(o: ScanOptions): string[] {
  const args = ['--progress', 'jsonl', '--min-confidence', String(o.minConfidence)];
  for (const g of o.exclude) { args.push('--exclude', g); }
  if (o.jobs && o.jobs > 0) { args.push('--jobs', String(Math.floor(o.jobs))); }
  if (o.lowPriority) { args.push('--low-priority', o.lowPriority); }
  return args;
}

/** Args following the configured base command. */
export function buildScanArgs(o: ScanOptions): string[] {
  const args = ['scan', o.file ?? o.workspaceRoot, '--format', 'json', ...commonArgs(o)];
  if (o.changedSince && !o.file) { args.push('--changed-since', o.changedSince); }
  return args;
}

export function buildDupesArgs(o: ScanOptions): string[] {
  return ['dupes', o.workspaceRoot, '--format', 'json', ...commonArgs(o)];
}

export function buildFixArgs(o: FixOptions): string[] {
  const args = ['fix', o.file ?? o.workspaceRoot, '--safety', o.safety, ...commonArgs(o)];
  if (o.dryRun) { args.push('--dry-run'); }
  return args;
}

/** `exclude list|add|remove`; the yaml is addressed explicitly so cwd (the scanner package) does not matter. */
export function buildExcludeArgs(root: string, verb: 'list' | 'add' | 'remove', glob?: string): string[] {
  const args = ['exclude', verb];
  if (glob !== undefined) { args.push(glob); }
  args.push('--config', `${root}/saropa_scan.yaml`);
  return args;
}

/** Parse CLI JSON output: a JSON array, {findings:[]}, or JSON-lines. Tolerates leading log noise. */
export function parseFindings(stdout: string): Finding[] {
  const t = stdout.trim();
  if (!t) {return [];}
  const pick = (v: unknown): Finding[] => {
    if (Array.isArray(v)) {return v.filter(isFinding);}
    if (v && typeof v === 'object' && Array.isArray((v as { findings?: unknown }).findings)) {
      return ((v as { findings: unknown[] }).findings).filter(isFinding);
    }
    return isFinding(v) ? [v] : [];
  };
  try { return pick(JSON.parse(t)); } catch { /* fall through to JSON lines */ }
  const out: Finding[] = [];
  for (const line of t.split(/\r?\n/)) {
    const s = line.trim();
    if (!s.startsWith('{') && !s.startsWith('[')) {continue;}
    try { out.push(...pick(JSON.parse(s))); } catch { /* ignore noise */ }
  }
  return out;
}

export function isFinding(v: unknown): v is Finding {
  if (!v || typeof v !== 'object') {return false;}
  const o = v as Record<string, unknown>;
  const r = o.range as Record<string, unknown> | undefined;
  return typeof o.ruleId === 'string' && typeof o.file === 'string' && isSafeRelativePath(o.file) && typeof o.message === 'string' &&
    !!r && typeof r.startLine === 'number' && typeof r.startCol === 'number' &&
    typeof r.endLine === 'number' && typeof r.endCol === 'number';
}

export function debounce<A extends unknown[]>(fn: (...a: A) => void, ms: number): ((...a: A) => void) & { cancel(): void } {
  let t: ReturnType<typeof setTimeout> | undefined;
  const d = (...a: A): void => { if (t) {clearTimeout(t);} t = setTimeout(() => { t = undefined; fn(...a); }, ms); };
  d.cancel = (): void => { if (t) {clearTimeout(t);} t = undefined; };
  return d;
}
