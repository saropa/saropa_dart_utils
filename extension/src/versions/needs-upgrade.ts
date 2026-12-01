/** Findings whose util needs a newer saropa_dart_utils than installed (pure). The CLI field is optional; absence means "no constraint known". */
import { Finding } from '../core/types';
import { needsUpgradeFor } from './version-info';
import { parseVersion } from './semver';

/** Minimum util version a finding requires, from any of the field names the scanner may use (tolerated, not guaranteed). */
export function findingMinVersion(f: Finding): string | undefined {
  const o = f as unknown as Record<string, unknown>;
  const nu = o.needsUpgrade;
  const cands: unknown[] = [o.requiresVersion, o.minUtilVersion, o.sinceVersion, o.since,
    typeof nu === 'string' ? nu : nu && typeof nu === 'object' ? ((nu as Record<string, unknown>).minVersion ?? (nu as Record<string, unknown>).version) : undefined];
  for (const c of cands) { if (typeof c === 'string' && parseVersion(c.replace(/^>=\s*/, ''))) { return c.replace(/^>=\s*/, '').trim(); } }
  return undefined;
}

/** `needs upgrade to >= 2.1.0` when the installed version is older than the finding requires; otherwise undefined. */
export function upgradeNote(f: Finding, installed: string | undefined): string | undefined {
  const min = findingMinVersion(f);
  return needsUpgradeFor(min, installed) ? `needs upgrade to >= ${min}` : undefined;
}
