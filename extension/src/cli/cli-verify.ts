/**
 * The last step of "Set Up Scanner" and of a build: the scanner discovery settled on is launched once, so setup never vouches for
 * one that does not run. The `dart run` fallback has its own consent and limit (cli-verify-fallback.ts).
 */
import * as os from 'os';
import * as path from 'path';
import * as vscode from 'vscode';
import { CliResolution } from './cli-discovery';
import { blockerText, setupImpossible } from './cli-setup-messages';
import { confirmFallback } from './cli-verify-fallback';
import { launchFailure } from './cli-verify-launch';
import { VerifyHost, refuse } from './cli-verify-report';
import { remedyBundled, remedyOnPath, remedySetting, remedyStoredCopy, scannerDoesNotRun, scannerMissing, scannerVerifying } from './scanner-notices';

export type { VerifyHost };

/** What repairs a scanner of this origin. Setup itself cannot: discovery would pick the same file again. */
export function remedy(r: CliResolution): string {
  if (r.source === 'setting') { return remedySetting(); }
  if (r.source === 'bundled') { return remedyBundled(); }
  if (r.source === 'path') { return remedyOnPath(r.exe ?? ''); }
  // `cached` and `built`: each lives in a folder of its own inside extension storage.
  return remedyStoredCopy(path.dirname(r.exe ?? ''));
}

/** Launches under a progress notification, from the project folder so a relative setting resolves as it does for a scan. */
function launch(r: CliResolution): Thenable<string | undefined> {
  const cwd = vscode.workspace.workspaceFolders?.[0]?.uri.fsPath ?? os.tmpdir();
  return vscode.window.withProgress({ location: vscode.ProgressLocation.Notification, title: scannerVerifying() }, () => launchFailure(r, cwd));
}

/** True when the scanner ran. Otherwise the reason (a warning naming the remedy, or "not checked") is already on screen. */
export async function confirmScanner(r: CliResolution, h: VerifyHost): Promise<boolean> {
  if (!vscode.workspace.isTrusted) {
    // Nothing is launched without trust, so there is nothing to confirm either.
    const text = setupImpossible(blockerText('untrusted'));
    return refuse(text, text, h);
  }
  // A build or download that discovery still cannot find afterwards leaves no file: nothing to launch, and no folder whose
  // deletion would help (the remedy below would name ".").
  if (!r.exe) { return refuse(scannerMissing(), `${r.display}: no scanner file after setup`, h); }
  if (r.source === 'dart-run') { return confirmFallback(r, h); }
  const failure = await launch(r);
  return failure === undefined || refuse(scannerDoesNotRun(r.display, remedy(r)), `${r.display}: ${failure}`, h);
}
