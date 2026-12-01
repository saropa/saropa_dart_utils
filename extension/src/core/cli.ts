/** Pure CLI helpers: command splitting, argument builders, output parsing, debounce. */
import { isSafeRelativePath } from './safe-path';
import { Finding, FixOptions, ScanOptions, ScanSummary } from './types';

export function splitCommand(cmd: string): string[] {
  const out: string[] = [];
  const re = /"([^"]*)"|'([^']*)'|(\S+)/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(cmd)) !== null) {out.push(m[1] ?? m[2] ?? m[3]);}
  return out;
}

/**
 * A git ref the user typed into a setting. It becomes `git diff <ref>` inside the CLI, so anything that could be read as an
 * option (`--output=FILE` overwrites a file) is refused: no leading '-', and only characters valid in ref expressions.
 */
export function isSafeGitRef(ref: string): boolean {
  return ref.length > 0 && ref.length <= 200 && !ref.startsWith('-') && /^[A-Za-z0-9._/~^@{}-]+$/.test(ref);
}

/** A path used as a positional argument must never be read as an option. */
export const safePositional = (p: string): string => (p.startsWith('-') ? `./${p}` : p);

/** Flags shared by scan/dupes/fix: progress protocol, excludes, jobs, low-priority mode. */
export function commonArgs(o: ScanOptions): string[] {
  const args = ['--progress', 'jsonl'];
  for (const g of o.exclude) { args.push(`--exclude=${g}`); }
  if (o.jobs && o.jobs > 0) { args.push('--jobs', String(Math.floor(o.jobs))); }
  if (o.lowPriority) { args.push('--low-priority', o.lowPriority); }
  return args;
}

/**
 * The CLI hides findings under 0.5 confidence unless told otherwise; `--min-confidence` overrides that default,
 * so the extension always passes its own threshold and the Problems panel agrees with the CLI.
 * (`fix` has no such flag and rejects it with exit 2.)
 */
const confidenceArgs = (o: ScanOptions): string[] => ['--min-confidence', String(o.minConfidence)];

/**
 * Exit codes: 0 clean and 1 findings are both a successful run; 130/143 mean SIGINT/SIGTERM (cancelled);
 * everything else (2 = tool error, 64, ...) is a failure.
 */
export type ExitKind = 'ok' | 'cancelled' | 'error';
export function classifyExit(code: number): ExitKind {
  if (code === 0 || code === 1) { return 'ok'; }
  return code === 130 || code === 143 ? 'cancelled' : 'error';
}

/** Args following the configured base command. A single file uses `--files` with an explicit root, so the root never depends on cwd. */
export function buildScanArgs(o: ScanOptions): string[] {
  const args = ['scan', o.workspaceRoot, '--format', 'json', ...commonArgs(o), ...confidenceArgs(o)];
  if (o.file) { args.push('--files', o.file); }
  else if (o.changedSince && isSafeGitRef(o.changedSince)) { args.push(`--changed-since=${o.changedSince}`); }
  if (o.noLog) { args.push('--no-log'); }
  return args;
}

export function buildDupesArgs(o: ScanOptions): string[] {
  const args = ['dupes', o.workspaceRoot, '--format', 'json', ...commonArgs(o), ...confidenceArgs(o)];
  if (o.complexityWeight === false) { args.push('--no-complexity-weight'); }
  if (o.noLog) { args.push('--no-log'); }
  return args;
}

export function buildFixArgs(o: FixOptions): string[] {
  const args = ['fix', safePositional(o.file ?? o.workspaceRoot), '--safety', o.safety, ...commonArgs(o)];
  if (o.dryRun) { args.push('--dry-run'); }
  if (o.comment) { args.push('--comment', o.comment); }
  if (o.git) { args.push('--git', '--commit-per', o.commitPer ?? 'run'); } else if (o.git === false) { args.push('--no-git'); }
  return args;
}

/** `exclude list|add|remove`; the yaml is addressed explicitly so cwd (the scanner package) does not matter. `list` asks for JSON. */
export function buildExcludeArgs(root: string, verb: 'list' | 'add' | 'remove', glob?: string): string[] {
  const args = ['exclude', verb];
  if (glob !== undefined) { args.push(glob); }
  if (verb === 'list') { args.push('--json'); }
  args.push('--config', `${root}/saropa_scan.yaml`);
  return args;
}

export const buildDoctorArgs = (root: string): string[] => ['doctor', '--json', '--root', root, '--progress', 'none'];
export const buildExplainArgs = (root: string, target: string): string[] => ['explain', target, '--root', root, '--progress', 'none'];

/** `exclude list --json` prints a JSON array of globs; older builds printed one per line (and a "(no excludes ...)" note). */
export function parseExcludeList(out: string): string[] {
  const t = out.trim();
  try {
    const v: unknown = JSON.parse(t);
    if (Array.isArray(v)) { return v.filter((g): g is string => typeof g === 'string'); }
  } catch { /* not JSON: fall through to lines */ }
  return t.split(/\r?\n/).map((l) => l.trim()).filter((l) => l.length > 0 && !l.startsWith('('));
}

const isNum = (v: unknown): v is number => typeof v === 'number' && Number.isFinite(v);
const countMap = (v: unknown): Record<string, number> => {
  const out: Record<string, number> = {};
  if (v && typeof v === 'object') { for (const [k, n] of Object.entries(v)) { if (isNum(n)) { out[k] = n; } } }
  return out;
};

/** Validate the `summary` object of `scan|dupes --format json`; undefined when absent or malformed. */
export function parseSummary(v: unknown): ScanSummary | undefined {
  if (!v || typeof v !== 'object') { return undefined; }
  const o = v as Record<string, unknown>;
  if (!isNum(o.total)) { return undefined; }
  return { total: o.total, filesScanned: isNum(o.filesScanned) ? o.filesScanned : 0, fixable: isNum(o.fixable) ? o.fixable : 0,
    bySeverity: countMap(o.bySeverity), byRule: countMap(o.byRule) };
}

/** Parse the full `--format json` report ({version, tool, summary, findings}); falls back to {@link parseFindings} for other shapes. */
export function parseScanReport(out: string): { findings: Finding[]; summary?: ScanSummary } {
  const findings = parseFindings(out);
  try {
    const v: unknown = JSON.parse(out.trim());
    if (v && typeof v === 'object' && !Array.isArray(v)) { return { findings, summary: parseSummary((v as { summary?: unknown }).summary) }; }
  } catch { /* noise or JSON lines: no summary */ }
  return { findings };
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
