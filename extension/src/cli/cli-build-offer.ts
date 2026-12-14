/**
 * vscode side of the build from bundled source: asks once per source hash, builds under a progress notification, and announces
 * success only after the new binary has run.
 */
import * as vscode from 'vscode';
import { BuildPlan, BuildResult, runBuild } from './cli-build';
import { CliResolution } from './cli-discovery';
import { execStreaming, nodeBuildIo } from './cli-node';
import { progressStep, progressTitle, setupButton, setupDone, setupFailed, setupPrompt, setupPromptDetail } from './cli-setup-messages';
import { VerifyHost, confirmScanner } from './cli-verify';
import { warnBuildFailed } from './scanner-warning';

/**
 * Remembered answers to the build prompt, stored as the SOURCE HASH answered (globalState, so it holds across workspaces).
 * Per hash, not one global flag: consent covers the exact code that was described, so a new bundled source asks again.
 * New key names (not the old boolean keys) so a stale `true` from the first version can never count as consent.
 */
export const BUILD_CONSENT_KEY = 'saropaUtils.cli.buildConsentHash';
export const BUILD_DECLINED_KEY = 'saropaUtils.cli.buildDeclinedHash';

type OkPlan = Extract<BuildPlan, { ok: true }>;

export interface BuildOffer extends VerifyHost {
  ctx: vscode.ExtensionContext;
  /** True while "Set Up Scanner" runs: that command is itself consent for whatever is bundled now. */
  requested: boolean;
}

/** `built` carries the version to announce once the binary has proved that it runs. */
export type BuildOutcome = { kind: 'declined' } | { kind: 'failed' } | { kind: 'built'; version: string };

/** Asks unless this exact source was already agreed to. Either answer is remembered for the hash. */
async function consent(o: BuildOffer, plan: OkPlan): Promise<boolean> {
  const hash = plan.source.hash;
  if (!o.requested && o.ctx.globalState.get<string>(BUILD_CONSENT_KEY) !== hash) {
    const pick = await vscode.window.showInformationMessage(setupPrompt(), { modal: true, detail: setupPromptDetail(plan.source.version, hash) }, setupButton());
    if (pick !== setupButton()) {
      await o.ctx.globalState.update(BUILD_DECLINED_KEY, hash);
      return false;
    }
  }
  await o.ctx.globalState.update(BUILD_CONSENT_KEY, hash);
  return true;
}

/** The actual build inside withProgress; every Dart output line goes to the output channel. */
function build(o: BuildOffer, plan: OkPlan): Thenable<BuildResult> {
  const options = { location: vscode.ProgressLocation.Notification, title: progressTitle(plan.source.version), cancellable: true };
  return vscode.window.withProgress(options, (progress, token) => {
    // Log both the bundled source and the private copy actually built, so a failure report shows nothing touched the workspace.
    o.log(`cli build: ${plan.dart} copy ${plan.source.dir} -> ${plan.srcCopy} -> ${plan.out}`);
    return runBuild(plan, {
      // Adapts BuildIo.exec's positional signature to execStreaming's options object.
      exec: (exe, args, cwd) => execStreaming({ exe, args, cwd, onLine: (l) => o.log(`  ${l}`), isCancelled: () => token.isCancellationRequested }),
      cancelled: () => token.isCancellationRequested,
      ...nodeBuildIo(),
      step: (s) => progress.report({ message: progressStep(s) }),
    });
  });
}

/** Consent, then the build. A failure is warned about here; success is not announced yet (see announceBuild). */
export async function offerScannerBuild(o: BuildOffer, plan: OkPlan): Promise<BuildOutcome> {
  if (!(await consent(o, plan))) { return { kind: 'declined' }; }
  const res = await build(o, plan);
  if (res.ok) { return { kind: 'built', version: res.version }; }
  o.log(`cli build: ${res.reason}: ${res.detail}`);
  void warnBuildFailed(setupFailed(res), res.detail, () => o.showLog());
  return { kind: 'failed' };
}

/** The binary a build of `plan` produces, for when discovery cannot see it (removed by antivirus right after the build). */
const expected = (plan: OkPlan): CliResolution => ({ source: 'built', exe: plan.out, args: [], display: `built from source (${plan.out})` });

/** Launches the new binary and only then says that the scanner is set up; otherwise the failure warning is the one message. */
export async function announceBuild(found: CliResolution, built: { plan: OkPlan; version: string }, h: VerifyHost): Promise<boolean> {
  const ran = await confirmScanner(found.source === 'built' ? found : expected(built.plan), h);
  if (ran) { void vscode.window.showInformationMessage(setupDone(built.version)); }
  return ran;
}
