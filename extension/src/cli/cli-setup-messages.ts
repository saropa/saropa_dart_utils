/**
 * User-facing text for scanner self-setup, in one place (single source of truth) and wrapped in `vscode.l10n.t` so it is
 * translation-ready: without an l10n bundle VS Code returns the English source string, so this works before any translation exists.
 * No first-person voice; plain language only.
 */
import * as vscode from 'vscode';
import { BuildBlocker, BuildResult } from './cli-build';

/** Button on the one-time consent prompt; compared against the pick, so it must be the same string in both places. */
export const setupButton = (): string => vscode.l10n.t('Set Up');
export const showLogButton = (): string => vscode.l10n.t('Show Log');

// The prompt names the source explicitly (shipped with the extension, not the workspace) so consent is informed: the user is
// agreeing to compile code that came with the extension they installed, and nothing from the open folder.
export const setupPrompt = (): string => vscode.l10n.t('Set up scanner (compile from source shipped with the extension)?');
export const setupPromptDetail = (version: string, hash: string): string =>
  vscode.l10n.t('Saropa Utils needs the saropa_scan scanner. It is compiled once with the Dart SDK from the scanner source shipped with this extension (version {0}, source {1}), in a private copy inside extension storage, and reused until that source changes. Nothing is written into the workspace.', version, hash);

export const progressTitle = (version: string): string => vscode.l10n.t('Saropa Utils: setting up scanner {0}', version);
export const progressStep = (s: 'pub-get' | 'compile'): string =>
  (s === 'pub-get' ? vscode.l10n.t('Fetching Dart dependencies...') : vscode.l10n.t('Compiling the scanner (this runs once)...'));

export const setupDone = (version: string): string => vscode.l10n.t('Saropa Utils: scanner {0} is set up.', version);

/** Plain description of each blocker; joined into "missing" messages so the user sees exactly what to install or open. */
export function blockerText(b: BuildBlocker): string {
  if (b === 'no-dart') { return vscode.l10n.t('Dart SDK not found on PATH'); }
  // Trust is named first because it is the one blocker the user can fix with a single click (Manage Workspace Trust).
  if (b === 'untrusted') { return vscode.l10n.t('this workspace is not trusted; trust it to set up the scanner'); }
  // The workspace is never searched any more (security), so the text must not suggest adding tool/scanner to the project.
  if (b === 'no-source') { return vscode.l10n.t('scanner source not bundled with this extension; reinstall or update the extension'); }
  return vscode.l10n.t('extension storage folder unavailable');
}
export const blockersText = (bs: BuildBlocker[]): string => bs.map(blockerText).join('; ');

export const setupImpossible = (missing: string): string => vscode.l10n.t('Saropa Utils: the scanner cannot be set up. Missing: {0}.', missing);
export const setupDeclined = (): string => vscode.l10n.t('Saropa Utils: scanner setup was declined. Scans use the slow Dart fallback until "Set Up Scanner" runs.');

/** Failure text per BuildResult reason; `detail` is the tail of the Dart output so the cause is visible without opening the log. */
export function setupFailed(r: Extract<BuildResult, { ok: false }>): string {
  if (r.reason === 'cancelled') { return vscode.l10n.t('Saropa Utils: scanner setup was cancelled.'); }
  if (r.reason === 'pub-get-failed') { return vscode.l10n.t('Saropa Utils: scanner setup failed while fetching Dart dependencies: {0}', r.detail); }
  if (r.reason === 'compile-failed') { return vscode.l10n.t('Saropa Utils: scanner setup failed while compiling: {0}', r.detail); }
  return vscode.l10n.t('Saropa Utils: scanner setup failed: {0}', r.detail);
}

export const currentScanner = (description: string): string => vscode.l10n.t('Saropa Utils: {0}', description);
