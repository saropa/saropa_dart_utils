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

export const setupPrompt = (): string => vscode.l10n.t('Set up scanner (build from source)?');
export const setupPromptDetail = (dir: string, version: string): string =>
  vscode.l10n.t('Saropa Utils needs the saropa_scan scanner. It is compiled once from {0} (version {1}) with the Dart SDK and reused until that version changes.', dir, version);

export const progressTitle = (version: string): string => vscode.l10n.t('Saropa Utils: setting up scanner {0}', version);
export const progressStep = (s: 'pub-get' | 'compile'): string =>
  (s === 'pub-get' ? vscode.l10n.t('Fetching Dart dependencies...') : vscode.l10n.t('Compiling the scanner (this runs once)...'));

export const setupDone = (version: string): string => vscode.l10n.t('Saropa Utils: scanner {0} is set up.', version);

/** Plain description of each blocker; joined into "missing" messages so the user sees exactly what to install or open. */
export function blockerText(b: BuildBlocker): string {
  if (b === 'no-dart') { return vscode.l10n.t('Dart SDK not found on PATH'); }
  if (b === 'no-source') { return vscode.l10n.t('scanner source (tool/scanner/pubspec.yaml) not found in the workspace or the extension'); }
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
