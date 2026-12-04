/** The warnings for "the scanner is not usable": a message plus the ways out (read why, set it up, copy the facts for a report). */
import * as vscode from 'vscode';
import { COPY_DIAGNOSTICS_COMMAND } from '../core/ids';
import { setupButton, showLogButton } from './cli-setup-messages';
import { copyDiagnosticsButton, manageTrustButton, warningActionFailed } from './scanner-notices';

/** Runs the copy command with what this warning knows: its own text and, when there is one, the underlying failure. */
const copy = (warning: string, failure?: string): Thenable<unknown> =>
  vscode.commands.executeCommand(COPY_DIAGNOSTICS_COMMAND, { warning, failure });

/** Runs the picked action. Callers void these warnings, so a failure is shown here or the click has no visible outcome. */
async function act(label: string, run: () => unknown): Promise<void> {
  try {
    await run();
  } catch (e) {
    // Not awaited: the error needs no answer.
    void vscode.window.showErrorMessage(warningActionFailed(label, e instanceof Error ? e.message : String(e)));
  }
}

/** The button that unblocks the scanner, and the command it runs. */
interface Unblock { label: string; command: string }

/** Shows `text` with `fix` between the log and the diagnostics copy, and runs the pick; dismissing it does nothing. */
async function warnWith(fix: Unblock, text: string, failure?: string): Promise<void> {
  const pick = await vscode.window.showWarningMessage(text, showLogButton(), fix.label, copyDiagnosticsButton());
  // Looked up by the picked label, so a dismissed notification (undefined) matches nothing.
  const actions: Record<string, () => unknown> = {
    [showLogButton()]: () => vscode.commands.executeCommand('saropaUtils.showRunLog'),
    [fix.label]: () => vscode.commands.executeCommand(fix.command),
    [copyDiagnosticsButton()]: () => copy(text, failure),
  };
  if (pick) { await act(pick, actions[pick]); }
}

/** The warning whose way out is "Set Up". `failure` only goes into copied diagnostics. */
export const warnWithScannerActions = (text: string, failure?: string): Promise<void> =>
  warnWith({ label: setupButton(), command: 'saropaUtils.setupScanner' }, text, failure);

/** The warning for setup blocked by Workspace Trust: "Set Up" would only repeat it, so the trust editor is offered instead. */
export const warnUntrusted = (text: string): Promise<void> => warnWith({ label: manageTrustButton(), command: 'workbench.trust.manage' }, text);

/**
 * The warning for a setup step that failed (build, or the scanner not running afterwards). Its "Show Log" opens the output
 * channel (where that output went), not the run log, and it offers no "Set Up": that is what has just failed.
 */
export async function warnBuildFailed(text: string, failure: string, showLog: () => void): Promise<void> {
  const pick = await vscode.window.showWarningMessage(text, showLogButton(), copyDiagnosticsButton());
  if (pick) { await act(pick, pick === showLogButton() ? showLog : () => copy(text, failure)); }
}
