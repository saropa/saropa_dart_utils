/**
 * "Set Up Scanner" ending on the `dart run` fallback: it is checked like a binary, but it compiles and runs a Dart package from
 * the workspace or the configured folder, so it needs trust (checked by the caller), explicit consent and a much longer limit.
 */
import * as os from 'os';
import * as vscode from 'vscode';
import { within } from '../core/bounded';
import { Token } from '../core/cancel-token';
import { FallbackCommand, fallbackCommand } from '../core/fallback-command';
import { DEFAULT_SCAN_COMMAND } from '../core/ids';
import { ScanCancelledError } from '../core/types';
import { getSetting } from '../core/vscode-settings';
import { CliResolution } from './cli-discovery';
import { launchFailure } from './cli-verify-launch';
import { VerifyHost, refuse } from './cli-verify-report';
import {
  fallbackCheckButton, fallbackCheckCancelled, fallbackCheckPrompt, fallbackCheckPromptDetail, fallbackCheckSkipped,
  fallbackVerifying, remedyFallback, scannerDoesNotRun,
} from './scanner-notices';

/** `dart run` may fetch packages and compile before it answers, so it gets far longer than a ready binary. */
export const FALLBACK_VERIFY_TIMEOUT_MS = 5 * 60_000;

type Ready = Extract<FallbackCommand, { ok: true }>;

/** The same settings and folder a scan would use, so the check answers for the command scans really run. */
function command(r: CliResolution): FallbackCommand {
  return fallbackCommand({
    command: getSetting<string>('command', DEFAULT_SCAN_COMMAND), scannerPath: getSetting<string>('scannerPath', ''),
    root: vscode.workspace.workspaceFolders?.[0]?.uri.fsPath ?? os.tmpdir(),
  }, r.exe);
}

/** Modal, naming the command and folder: running "Set Up Scanner" is not by itself agreeing to run code from that folder. */
async function consented(c: Ready): Promise<boolean> {
  const detail = fallbackCheckPromptDetail([c.exe, ...c.args, '--version'].join(' '), c.cwd);
  return (await vscode.window.showInformationMessage(fallbackCheckPrompt(), { modal: true, detail }, fallbackCheckButton())) === fallbackCheckButton();
}

/** Runs the check under a cancellable notification. Rejects with ScanCancelledError or TimeLimitError. */
function launch(c: Ready): Thenable<string | undefined> {
  const options = { location: vscode.ProgressLocation.Notification, title: fallbackVerifying(), cancellable: true };
  return vscode.window.withProgress(options, (_progress, cancel) => within(new Set<Token>(), FALLBACK_VERIFY_TIMEOUT_MS, (t) => {
    cancel.onCancellationRequested(() => t.cancel());
    // The token covers both the limit and the user, and kills the process tree through the launch's own poll.
    return launchFailure(c, c.cwd, { limitMs: FALLBACK_VERIFY_TIMEOUT_MS, cancelled: () => t.cancelled });
  }));
}

/** A visible "nothing was checked", never counted as success. */
function unchecked(text: string, h: VerifyHost): false {
  h.log(`cli setup: ${text}`);
  void vscode.window.showInformationMessage(text);
  return false;
}

/** The warning for a fallback that cannot be run, with the settings that shape it as the remedy. */
const fail = (r: CliResolution, failure: string, h: VerifyHost): false =>
  refuse(scannerDoesNotRun(r.display, remedyFallback()), `${r.display}: ${failure}`, h);

/** The launch and what it means: ran, failed or hung (warning with the remedy), or cancelled by the user. */
async function check(r: CliResolution, c: Ready, h: VerifyHost): Promise<boolean> {
  try {
    const failure = await launch(c);
    return failure === undefined || fail(r, failure, h);
  } catch (e) {
    if (e instanceof ScanCancelledError) { return unchecked(fallbackCheckCancelled(), h); }
    return fail(r, e instanceof Error ? e.message : String(e), h);
  }
}

/** True when the fallback answered `--version`. Every other outcome has already put a message on screen. */
export async function confirmFallback(r: CliResolution, h: VerifyHost): Promise<boolean> {
  const c = command(r);
  if (!c.ok) { return fail(r, c.error, h); }
  if (!(await consented(c))) { return unchecked(fallbackCheckSkipped(), h); }
  return check(r, c, h);
}
