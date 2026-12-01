/**
 * Pure decision logic for the version-sync toast: given what the workspace looks like and what the user already
 * answered, which (if any) nudge to show. The vscode wiring lives in nudge.ts.
 */
import { ProjectUtilsInfo } from './version-info';
import { isOlder, maxVersion } from './semver';

export type NudgeDecision =
  | { kind: 'none'; reason: string }
  | { kind: 'add'; targets: ProjectUtilsInfo[] }
  | { kind: 'upgrade'; targets: ProjectUtilsInfo[]; to: string; source: 'catalog' | 'pub.dev' };

export interface NudgeInput {
  projects: readonly ProjectUtilsInfo[];
  /** Findings that a saropa_dart_utils member would replace ("findings suggest it"). */
  opportunities: number;
  catalogTarget?: string;
  /** Only present when the opt-in pub.dev lookup produced a value. */
  latest?: string;
  enabled: boolean;
  trusted: boolean;
  /** "Don't ask again for this workspace". */
  dismissed: boolean;
  /** "Not now": epoch ms until which the nudge stays quiet. */
  snoozedUntil?: number;
  now: number;
  /** Already shown in this session for this workspace. */
  shownThisSession: boolean;
}

export const SNOOZE_MS = 24 * 60 * 60 * 1000;

const none = (reason: string): NudgeDecision => ({ kind: 'none', reason });

/** Upgrade candidates: hosted/git/path projects with a known resolved version older than `to`; path dependencies are the user's own checkout and never nudged. */
function upgradeTargets(projects: readonly ProjectUtilsInfo[], to: string): ProjectUtilsInfo[] {
  return projects.filter((p) => p.installed && p.source !== 'path' && p.resolved !== undefined && isOlder(p.resolved, to));
}

export function decideNudge(i: NudgeInput): NudgeDecision {
  if (!i.enabled) { return none('disabled'); }
  if (!i.trusted) { return none('untrusted'); }
  if (i.dismissed) { return none('dismissed'); }
  if (i.snoozedUntil !== undefined && i.now < i.snoozedUntil) { return none('snoozed'); }
  if (i.shownThisSession) { return none('shown this session'); }
  const users = i.projects.filter((p) => p.installed);
  if (users.length === 0) {
    const targets = i.projects.filter((p) => !p.aggregator);
    return i.opportunities > 0 && targets.length > 0 ? { kind: 'add', targets } : none('no dependency and no opportunities');
  }
  // The newest version we know of: the catalog's target, or pub.dev's when the user opted in to the lookup.
  const to = maxVersion(i.catalogTarget, i.latest);
  if (!to) { return none('no target version known'); }
  const targets = upgradeTargets(users, to);
  if (targets.length === 0) { return none('up to date'); }
  return { kind: 'upgrade', targets, to, source: i.latest && to === i.latest && to !== i.catalogTarget ? 'pub.dev' : 'catalog' };
}
