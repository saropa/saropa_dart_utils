/** Minimal semantic-version helpers for pub versions (pure). Pre-release sorts below its release; build metadata is ignored. */

export interface ParsedVersion { major: number; minor: number; patch: number; pre: string[] }

const VERSION_RE = /^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$/;

export function parseVersion(text: string): ParsedVersion | undefined {
  const m = VERSION_RE.exec(text.trim());
  if (!m) { return undefined; }
  return { major: Number(m[1]), minor: Number(m[2]), patch: Number(m[3]), pre: m[4] ? m[4].split('.') : [] };
}

function comparePre(a: string[], b: string[]): number {
  if (a.length === 0 && b.length === 0) { return 0; }
  if (a.length === 0) { return 1; }
  if (b.length === 0) { return -1; }
  for (let i = 0; i < Math.max(a.length, b.length); i++) {
    if (a[i] === undefined) { return -1; }
    if (b[i] === undefined) { return 1; }
    const an = /^\d+$/.test(a[i]); const bn = /^\d+$/.test(b[i]);
    if (an && bn) { const d = Number(a[i]) - Number(b[i]); if (d !== 0) { return d < 0 ? -1 : 1; } }
    else if (an !== bn) { return an ? -1 : 1; }
    else if (a[i] !== b[i]) { return a[i] < b[i] ? -1 : 1; }
  }
  return 0;
}

/** -1, 0 or 1; undefined when either side is not a valid version. */
export function compareVersions(a: string, b: string): -1 | 0 | 1 | undefined {
  const x = parseVersion(a); const y = parseVersion(b);
  if (!x || !y) { return undefined; }
  for (const k of ['major', 'minor', 'patch'] as const) { if (x[k] !== y[k]) { return x[k] < y[k] ? -1 : 1; } }
  return comparePre(x.pre, y.pre) as -1 | 0 | 1;
}

/** True only when both parse and `a` is strictly older than `b`. */
export const isOlder = (a: string, b: string): boolean => compareVersions(a, b) === -1;

/** The newer of two optional versions (invalid ones are ignored). */
export function maxVersion(a?: string, b?: string): string | undefined {
  if (a && !parseVersion(a)) { a = undefined; }
  if (b && !parseVersion(b)) { b = undefined; }
  if (!a || !b) { return a ?? b; }
  return compareVersions(a, b) === -1 ? b : a;
}

/**
 * Does a pub constraint admit `version`? Handles `any`, exact, `^x.y.z` and `>=/>/<=/<` ranges.
 * Undefined when the constraint cannot be understood (callers then fall back to a safe default).
 */
export function constraintAllows(constraint: string | undefined, version: string): boolean | undefined {
  const c = (constraint ?? '').trim().replace(/^["']|["']$/g, '');
  if (c === '' || c === 'any') { return true; }
  const v = parseVersion(version);
  if (!v) { return undefined; }
  const caret = /^\^(\d+\.\d+\.\d+\S*)$/.exec(c);
  if (caret) {
    const lo = parseVersion(caret[1]); if (!lo) { return undefined; }
    // ^0.y.z only admits 0.y.*; ^0.0.z only 0.0.z (pub follows semver caret rules).
    const upper = lo.major > 0 ? `${lo.major + 1}.0.0` : lo.minor > 0 ? `0.${lo.minor + 1}.0` : `0.0.${lo.patch + 1}`;
    return compareVersions(version, caret[1])! >= 0 && compareVersions(version, upper)! < 0;
  }
  const parts = c.split(/\s+/).filter(Boolean);
  let ok = true;
  for (const p of parts) {
    const m = /^(>=|<=|>|<|=)?(\d+\.\d+\.\d+\S*)$/.exec(p);
    if (!m) { return undefined; }
    const cmp = compareVersions(version, m[2])!;
    const pass = m[1] === '>=' ? cmp >= 0 : m[1] === '>' ? cmp > 0 : m[1] === '<=' ? cmp <= 0 : m[1] === '<' ? cmp < 0 : cmp === 0;
    ok = ok && pass;
  }
  return ok;
}
