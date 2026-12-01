/** The version-sync toast: decides with nudge-logic, shows at most once per session per workspace, routes the actions. */
import * as vscode from 'vscode';
import { getSetting } from '../core/vscode-settings';
import { NudgeDecision, SNOOZE_MS, decideNudge } from './nudge-logic';
import { addPackage, upgradePackage } from './package-actions';
import { UTILS_PACKAGE } from './pubspec-parse';
import { VersionSync } from './version-sync';

const DISMISSED_KEY = 'saropaUtils.versionNudge.dismissed';
const SNOOZE_KEY = 'saropaUtils.versionNudge.snoozedUntil';
const NOT_NOW = 'Not now';
const NEVER = "Don't ask again for this workspace";
/** Workspaces already nudged in this session (module state resets with the extension host, which is the intent). */
const shown = new Set<string>();

export function decisionFor(ctx: vscode.ExtensionContext, sync: VersionSync, opportunities: number, workspaceKey: string): NudgeDecision {
  return decideNudge({
    projects: sync.current.projects, opportunities, catalogTarget: sync.current.catalogTarget, latest: sync.current.latest,
    enabled: getSetting<boolean>('versionNudge.enabled', true), trusted: vscode.workspace.isTrusted,
    dismissed: ctx.workspaceState.get<boolean>(DISMISSED_KEY, false), snoozedUntil: ctx.workspaceState.get<number>(SNOOZE_KEY),
    now: Date.now(), shownThisSession: shown.has(workspaceKey),
  });
}

/** Never throws, never blocks activation. Call after findings change or pubspecs change. */
export async function maybeShowNudge(ctx: vscode.ExtensionContext, sync: VersionSync, opportunities: number, workspaceKey: string): Promise<void> {
  const d = decisionFor(ctx, sync, opportunities, workspaceKey);
  if (d.kind === 'none') { return; }
  shown.add(workspaceKey);
  const label = d.kind === 'add' ? `Add ${UTILS_PACKAGE}` : `Upgrade to ${d.to}`;
  const text = d.kind === 'add'
    ? `Saropa Utils found ${opportunities} place(s) that ${UTILS_PACKAGE} could replace, but it is not a dependency yet.`
    : `${UTILS_PACKAGE} ${d.targets[0].resolved ?? ''} is older than ${d.to} (${d.source === 'pub.dev' ? 'latest on pub.dev' : 'the version the scanner catalog was built for'}). Newer helpers may be missing.`;
  const choice = await vscode.window.showInformationMessage(text, label, NOT_NOW, NEVER);
  if (choice === NOT_NOW) { await ctx.workspaceState.update(SNOOZE_KEY, Date.now() + SNOOZE_MS); }
  else if (choice === NEVER) { await ctx.workspaceState.update(DISMISSED_KEY, true); }
  else if (choice === label) {
    const ok = d.kind === 'add' ? await addPackage(d.targets) : await upgradePackage(d.targets, d.to);
    if (ok) { await sync.refresh(); }
  }
}
