/** What discovery reads from this window and globalState: the build probe, its inputs, and what is remembered about builds. */
import * as vscode from 'vscode';
import { DEFAULT_SCAN_COMMAND } from '../core/ids';
import { getSetting } from '../core/vscode-settings';
import { BuildPlan, planBuild } from './cli-build';
import { BUILD_DECLINED_KEY } from './cli-build-offer';
import { DiscoveryDeps } from './cli-discovery';
import { DECLINED_KEY } from './cli-download-offer';
import { nodeBuildFs, nodeDiscoveryFs } from './cli-node';
import { blockersText } from './cli-setup-messages';

/**
 * globalState key holding the path of a built binary that failed its launch check. In globalState so later windows skip it
 * too; the file itself stays, because a finished build folder is never deleted (see cli-build.ts).
 */
export const BUILD_REJECTED_KEY = 'saropaUtils.cli.buildRejectedExe';

/** True when the build of the current source is known not to run. The path contains the source hash, so new source is new. */
export const isRejected = (ctx: vscode.ExtensionContext, plan?: BuildPlan): boolean =>
  plan?.ok === true && ctx.globalState.get<string>(BUILD_REJECTED_KEY) === plan.out;

/** Stores the verdict of a launch check on the build of `plan`: a binary that ran clears an earlier rejection. */
export const recordLaunch = (ctx: vscode.ExtensionContext, plan: Extract<BuildPlan, { ok: true }>, ran: boolean): Thenable<void> =>
  ctx.globalState.update(BUILD_REJECTED_KEY, ran ? undefined : plan.out);

/** The user said no to building exactly this source; a different hash (extension update) is a new question. */
export const declinedFor = (ctx: vscode.ExtensionContext, hash: string): boolean => ctx.globalState.get<string>(BUILD_DECLINED_KEY) === hash;

/**
 * Probe Dart + the bundled scanner source once per resolution (a few stats plus hashing the source files). No workspace
 * folder is passed: the build never reads workspace source. Trust is read live so a just-granted trust takes effect.
 */
export const probeBuild = (ctx: vscode.ExtensionContext): Promise<BuildPlan> =>
  planBuild({ platform: process.platform, extensionPath: ctx.extensionPath, storagePath: ctx.globalStorageUri.fsPath,
    trusted: vscode.workspace.isTrusted, ...nodeDiscoveryFs(), ...nodeBuildFs() });

/** The build-related discovery fields. A rejected binary is invisible and not rebuilt, unless `retryRejected` asks for it. */
function buildDeps(ctx: vscode.ExtensionContext, plan: BuildPlan | undefined, retryRejected: boolean): Partial<DiscoveryDeps> {
  if (!plan) { return {}; }
  if (!plan.ok) { return { buildBlocker: blockersText(plan.blockers) }; }
  const hidden = !retryRejected && isRejected(ctx, plan);
  return { builtPath: hidden ? undefined : plan.out, buildAvailable: true, buildDeclined: hidden || declinedFor(ctx, plan.source.hash) };
}

/** `plan` feeds the build-related discovery fields; without it discovery behaves as before (no build step). */
export const discoveryDeps = (ctx: vscode.ExtensionContext, plan?: BuildPlan, retryRejected = false): DiscoveryDeps => ({
  platform: process.platform, arch: process.arch, extensionPath: ctx.extensionPath, storagePath: ctx.globalStorageUri.fsPath,
  settingPath: getSetting<string>('cli.path', ''), downloadDeclined: ctx.globalState.get<boolean>(DECLINED_KEY, false),
  legacyCommand: getSetting<string>('command', DEFAULT_SCAN_COMMAND), ...nodeDiscoveryFs(), ...buildDeps(ctx, plan, retryRejected),
});
