/** Friendly untrusted-workspace prompt shared by activation and commands (vscode-facing, kept tiny so it can be unit tested with a mock). */
import * as vscode from 'vscode';
import { UNTRUSTED_MESSAGE, UntrustedWorkspaceError } from './trust';

const MANAGE_TRUST = 'Manage Workspace Trust';

/** Explain why scanning is off and offer the built-in trust editor. */
export function promptTrust(): void {
  void vscode.window.showWarningMessage(UNTRUSTED_MESSAGE, MANAGE_TRUST)
    .then((c) => { if (c === MANAGE_TRUST) { void vscode.commands.executeCommand('workbench.trust.manage'); } });
}

/** True (after showing the trust prompt) when `e` is the untrusted-workspace refusal; callers then skip their own error toast. */
export function handleUntrusted(e: unknown): boolean {
  if (!(e instanceof UntrustedWorkspaceError)) { return false; }
  promptTrust();
  return true;
}
