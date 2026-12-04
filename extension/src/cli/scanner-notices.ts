/**
 * Notifications about the scanner's state, in one place. Each string is a literal argument of `vscode.l10n.t` so static
 * extraction collects it; passing a constant imported from elsewhere would hide the text from the extractor.
 */
import * as vscode from 'vscode';

/** "Refresh Catalog" regenerated the catalog. */
export const catalogRefreshed = (): string => vscode.l10n.t('Saropa catalog refreshed.');

/**
 * "Refresh Catalog" had nothing to regenerate from. States only what the refusal proves: the scanner may be bundled, from PATH
 * or a setting, `dart run` outside a checkout, or pointed elsewhere, so nothing is claimed about the loaded catalog's origin.
 */
export const catalogNotRegenerated = (): string =>
  vscode.l10n.t('Saropa Utils: Catalog not regenerated: the scanner found no saropa_dart_utils library source to build it from. The loaded catalog stays in use.');

/** "Refresh Catalog" failed. `reason` is the raw error text, passed as a placeholder so the sentence around it can be translated. */
export const catalogRefreshFailed = (reason: string): string => vscode.l10n.t('Catalog refresh failed: {0}', reason);

/** The startup self-check could not get any answer from the scanner. */
export const selfCheckFailed = (): string =>
  vscode.l10n.t('Saropa Utils: the scanner cannot run on this machine, so scans will fail. See the run log for the reason, or set up the scanner.');

/** Button on the scanner warnings; compared against the pick, so every use goes through here. */
export const copyDiagnosticsButton = (): string => vscode.l10n.t('Copy Diagnostics');

/** A button on a scanner warning threw. `button` is its label, `reason` the raw error text. */
export const warningActionFailed = (button: string, reason: string): string => vscode.l10n.t('Saropa Utils: "{0}" failed: {1}', button, reason);

/** Progress title while "Set Up Scanner" launches the scanner it settled on. */
export const scannerVerifying = (): string => vscode.l10n.t('Saropa Utils: checking that the scanner runs...');

/** Setup ended on a scanner that does not run. `origin` says which one, `remedy` what repairs it; the error is in the log. */
export const scannerDoesNotRun = (origin: string, remedy: string): string =>
  vscode.l10n.t('Saropa Utils: the scanner does not run: {0}. {1} See the log for the error.', origin, remedy);

/** Setup ran its build or download, yet no scanner file is there to launch. */
export const scannerMissing = (): string =>
  vscode.l10n.t('Saropa Utils: no scanner file was found after setup. Check the log and any antivirus quarantine, then run "Set Up Scanner" again.');

/** A download the user asked for failed. `reason` is the raw error text. */
export const downloadFailed = (reason: string): string => vscode.l10n.t('Saropa Utils: the scanner download failed: {0}', reason);

/** Button on the untrusted-workspace setup warning; compared against the pick, so every use goes through here. */
export const manageTrustButton = (): string => vscode.l10n.t('Manage Workspace Trust');

/** Remedy for a scanner named by the user's own setting. */
export const remedySetting = (): string => vscode.l10n.t('Correct or clear the saropaUtils.cli.path setting.');

/** Remedy for the binary inside the installed extension, which setup cannot replace. */
export const remedyBundled = (): string => vscode.l10n.t('Reinstall or update the extension, or set saropaUtils.cli.path to a working scanner.');

/** Remedy for a scanner found on PATH, which belongs to the user. */
export const remedyOnPath = (file: string): string => vscode.l10n.t('Replace or remove {0}, or set saropaUtils.cli.path to a working scanner.', file);

/** Remedy for a downloaded or built copy: setup reuses it while it exists, and a build cannot replace a folder left behind. */
export const remedyStoredCopy = (folder: string): string => vscode.l10n.t('Delete the folder {0}, then run "Set Up Scanner" again.', folder);

/** Remedy for the `dart run` fallback, which depends on settings and on the package it runs. */
export const remedyFallback = (): string =>
  vscode.l10n.t('Check the saropaUtils.command and saropaUtils.scannerPath settings, or set saropaUtils.cli.path to a working scanner.');

/** Consent question before "Set Up Scanner" launches the `dart run` fallback. */
export const fallbackCheckPrompt = (): string => vscode.l10n.t('Run the Dart fallback once to check that it works?');

/** What agreeing runs. `command` is the launcher and its arguments, `folder` where it runs. */
export const fallbackCheckPromptDetail = (command: string, folder: string): string =>
  vscode.l10n.t('This runs "{0}" in {1}. Dart may fetch packages and compile code from that folder first.', command, folder);

/** Consent button; compared against the pick, so every use goes through here. */
export const fallbackCheckButton = (): string => vscode.l10n.t('Run Check');

/** Progress title while the fallback is checked. */
export const fallbackVerifying = (): string => vscode.l10n.t('Saropa Utils: checking the Dart fallback (the first run may compile)...');

/** The consent question was declined. */
export const fallbackCheckSkipped = (): string => vscode.l10n.t('Saropa Utils: the Dart fallback was not checked.');

/** The check was cancelled from its notification. */
export const fallbackCheckCancelled = (): string => vscode.l10n.t('Saropa Utils: the Dart fallback check was cancelled.');

/** Progress title while the facts are gathered; running the scanner can take a while. */
export const diagnosticsCollecting = (): string => vscode.l10n.t('Saropa Utils: collecting scanner diagnostics...');

/** Confirms that the clipboard now holds the diagnostics. */
export const diagnosticsCopied = (): string => vscode.l10n.t('Saropa Utils: scanner diagnostics copied to the clipboard.');

/** The clipboard refused. `reason` is the raw error text. */
export const diagnosticsCopyFailed = (reason: string): string => vscode.l10n.t('Saropa Utils: scanner diagnostics could not be copied: {0}', reason);
