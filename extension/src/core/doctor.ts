/** Parse and format `saropa_scan doctor --json` (pure; the output channel shows the text). */
export type DoctorStatus = 'ok' | 'warn' | 'fail' | string;
export interface DoctorCheck { id: string; status: DoctorStatus; summary: string; hint?: string; lines: string[] }
export interface DoctorReport { root: string; scanner: string; ok: boolean; blockers: number; warnings: number; checks: DoctorCheck[] }

const str = (v: unknown): string => (typeof v === 'string' ? v : '');
const num = (v: unknown): number => (typeof v === 'number' && Number.isFinite(v) ? v : 0);

/**
 * The JSON object in `doctor --json` output, or undefined when none parses. `dart run` may print build notices ahead of the
 * report, so parsing starts at the first line that opens an object. Every reader of doctor output goes through here, so one
 * cannot tolerate the notices while another silently drops the whole report.
 */
function extractDoctorJson(text: string): unknown {
  // No line opens an object (-1): parse the whole text, which still accepts indented JSON.
  const start = text.search(/^\{/m);
  try { return JSON.parse(text.slice(Math.max(start, 0)).trim()) as unknown; } catch { return undefined; }
}

/** Undefined when the text is not a doctor report. */
export function parseDoctor(text: string): DoctorReport | undefined {
  const o = extractDoctorJson(text) as Record<string, unknown> | undefined;
  // Valid JSON of another shape (a scalar, or no `checks` list) is not a report either.
  if (!o || typeof o !== 'object' || !Array.isArray(o.checks)) { return undefined; }
  const checks: DoctorCheck[] = [];
  for (const c of o.checks as unknown[]) {
    if (!c || typeof c !== 'object') { continue; }
    const r = c as Record<string, unknown>;
    const data = r.data && typeof r.data === 'object' ? (r.data as Record<string, unknown>) : {};
    const lines = Array.isArray(data.lines) ? data.lines.filter((l): l is string => typeof l === 'string') : [];
    checks.push({ id: str(r.id), status: str(r.status) || 'ok', summary: str(r.summary), hint: str(r.hint) || undefined, lines });
  }
  return { root: str(o.root), scanner: str(o.scanner), ok: o.ok === true, blockers: num(o.blockers), warnings: num(o.warnings), checks };
}

export function formatDoctor(r: DoctorReport): string {
  const out = [`saropa_scan doctor ${r.scanner} (root ${r.root})`,
    `${r.ok ? 'OK' : 'BLOCKED'}: ${r.blockers} blocker(s), ${r.warnings} warning(s)`];
  for (const c of r.checks) {
    out.push(`[${c.status.padEnd(4)}] ${c.id}: ${c.summary}`);
    for (const l of c.lines) { out.push(`         ${l}`); }
    if (c.hint) { out.push(`         fix: ${c.hint}`); }
  }
  return out.join('\n');
}

/** What the `versions` check of `doctor --json` reports: the catalog's target util version and what the scanner found locked. */
export interface DoctorVersions { catalogTarget?: string; locked?: string; scanner?: string }

/** Tolerant: undefined fields when the check is absent (older CLI) or the text is not a doctor report. */
export function parseDoctorVersions(text: string): DoctorVersions {
  // Same extraction as parseDoctor: build notices ahead of the report must not erase the version facts.
  const o = extractDoctorJson(text);
  const checks = o && typeof o === 'object' ? (o as { checks?: unknown }).checks : undefined;
  if (!Array.isArray(checks)) { return {}; }
  const hit = checks.find((c): c is Record<string, unknown> => !!c && typeof c === 'object' && (c as { id?: unknown }).id === 'versions');
  const data = hit?.data && typeof hit.data === 'object' ? (hit.data as Record<string, unknown>) : {};
  const s = (v: unknown): string | undefined => (typeof v === 'string' && v !== '' ? v : undefined);
  return { catalogTarget: s(data.catalogTarget), locked: s(data.locked), scanner: s(data.scanner) };
}
