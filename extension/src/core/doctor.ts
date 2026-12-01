/** Parse and format `saropa_scan doctor --json` (pure; the output channel shows the text). */
export type DoctorStatus = 'ok' | 'warn' | 'fail' | string;
export interface DoctorCheck { id: string; status: DoctorStatus; summary: string; hint?: string; lines: string[] }
export interface DoctorReport { root: string; scanner: string; ok: boolean; blockers: number; warnings: number; checks: DoctorCheck[] }

const str = (v: unknown): string => (typeof v === 'string' ? v : '');
const num = (v: unknown): number => (typeof v === 'number' && Number.isFinite(v) ? v : 0);

/** Undefined when the text is not a doctor report. */
export function parseDoctor(text: string): DoctorReport | undefined {
  let o: Record<string, unknown>;
  try { o = JSON.parse(text.trim()) as Record<string, unknown>; } catch { return undefined; }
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
  let o: unknown;
  try { o = JSON.parse(text.trim()); } catch { return {}; }
  const checks = o && typeof o === 'object' ? (o as { checks?: unknown }).checks : undefined;
  if (!Array.isArray(checks)) { return {}; }
  const hit = checks.find((c): c is Record<string, unknown> => !!c && typeof c === 'object' && (c as { id?: unknown }).id === 'versions');
  const data = hit?.data && typeof hit.data === 'object' ? (hit.data as Record<string, unknown>) : {};
  const s = (v: unknown): string | undefined => (typeof v === 'string' && v !== '' ? v : undefined);
  return { catalogTarget: s(data.catalogTarget), locked: s(data.locked), scanner: s(data.scanner) };
}
