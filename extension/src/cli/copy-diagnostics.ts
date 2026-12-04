/** vscode side of "Copy Diagnostics": gathers the facts behind a scanner warning, puts them on the clipboard and says so. */
import * as os from 'os';
import * as vscode from 'vscode';
import { untilCancelled } from '../core/bounded';
import { Token } from '../core/cancel-token';
import { formatDoctor, parseDoctor } from '../core/doctor';
import { COPY_DIAGNOSTICS_COMMAND } from '../core/ids';
import { formatDiagnostics, redact } from '../core/scanner-diagnostics';
import { CancelToken, ScannerClient } from '../core/types';
import type { CliManager } from './cli-manager';
import { diagnosticsCollecting, diagnosticsCopied, diagnosticsCopyFailed } from './scanner-notices';
import { userIdentity } from './user-identity';

/** Limit on the scanner calls made for one report; the `dart run` fallback may compile first. */
export const DIAGNOSTICS_TIMEOUT_MS = 120_000;
/** Discovery still unfinished after this is waiting on something (a dialog, a build): report that instead of waiting too. */
export const DIAGNOSTICS_DISCOVERY_MS = 10_000;

export interface DiagnosticsHost {
  ctx: vscode.ExtensionContext;
  cli: Pick<CliManager, 'pending'>;
  client: Pick<ScannerClient, 'doctor' | 'version'>;
  root(): string;
}

/** What the warning that carried the button knows. */
export interface WarningFacts { warning?: string; failure?: string }

/** Scanner origin, and whether discovery finished. */
interface Source { text: string; ready: boolean }
/** Doctor section and the scanner version learned along the way. */
interface Doctor { text: string; version: string }

/** Anything can be thrown, so a non-Error is stringified. */
const reason = (e: unknown): string => (e instanceof Error ? e.message : String(e));

/** A token cancelled after `ms`; `done` drops the timer. */
function deadline(token: Token, ms: number): { done(): void } {
  const timer = setTimeout(() => token.cancel(), ms);
  return { done: () => clearTimeout(timer) };
}

/**
 * Where the scanner comes from. `ready` is false while discovery is stuck, because a scanner call would wait behind it. The
 * wait ends at the discovery deadline or as soon as `cancel` fires, whichever is first.
 */
async function scannerSource(h: DiagnosticsHost, cancel: CancelToken): Promise<Source> {
  const pending = h.cli.pending();
  if (!pending) { return { text: 'unknown (discovery has not started)', ready: true }; }
  // A token of its own: running out of the discovery wait must not cancel the rest of the report.
  const token = new Token();
  cancel.onCancel(() => token.cancel());
  const limit = deadline(token, DIAGNOSTICS_DISCOVERY_MS);
  try {
    const r = await untilCancelled(token, pending);
    return { text: `${r.source}: ${r.display}${r.warning ? ` (${r.warning})` : ''}`, ready: true };
  } catch (e) {
    return { text: `unknown (discovery did not finish: ${reason(e)})`, ready: false };
  } finally {
    limit.done();
  }
}

/** `--version`, for when doctor printed no report to take the version from. */
async function probeVersion(h: DiagnosticsHost, token: CancelToken): Promise<string> {
  // Out of time or cancelled: do not start another process only to kill it.
  if (token.cancelled) { return 'unknown (cancelled or timed out)'; }
  try {
    const out = await untilCancelled(token, h.client.version?.(h.root(), token) ?? Promise.resolve(''));
    return out.trim() || 'unknown';
  } catch (e) {
    return `unknown (${reason(e)})`;
  }
}

/** A doctor run made for this report: the formatted report, the raw output, or the error. */
async function runDoctor(h: DiagnosticsHost, token: CancelToken): Promise<Doctor> {
  try {
    const raw = await untilCancelled(token, h.client.doctor(h.root(), token));
    const report = parseDoctor(raw);
    if (report) { return { text: formatDoctor(report), version: report.scanner || 'unknown' }; }
    return { text: raw.trim() || '(no output)', version: await probeVersion(h, token) };
  } catch (e) {
    return { text: `error: ${reason(e)}`, version: await probeVersion(h, token) };
  }
}

/** Why no scanner call should be made for this report, or undefined. */
function skipReason(h: DiagnosticsHost, source: Source, token: CancelToken): string | undefined {
  if (!h.root()) { return 'no workspace folder is open'; }
  // Before the discovery test: a cancel also ends the discovery wait, and is then the reason to report.
  if (token.cancelled) { return 'cancelled or timed out'; }
  return source.ready ? undefined : 'scanner discovery has not finished';
}

/** Skips the scanner where calling it could only hang, fail for want of a folder, or go against a cancel. */
function doctorFacts(h: DiagnosticsHost, source: Source, token: CancelToken): Promise<Doctor> {
  const skip = skipReason(h, source, token);
  return skip ? Promise.resolve({ text: `not run: ${skip}`, version: 'unknown' }) : runDoctor(h, token);
}

/** Gathers the facts in order: the source first, because it decides whether the scanner may be called. */
async function report(h: DiagnosticsHost, about: WarningFacts, token: CancelToken): Promise<string> {
  const source = await scannerSource(h, token);
  const doctor = await doctorFacts(h, source, token);
  return formatDiagnostics({
    extensionVersion: String(h.ctx.extension.packageJSON?.version ?? 'unknown'),
    os: `${process.platform} ${os.release()} ${process.arch}`,
    scannerSource: source.text, scannerVersion: doctor.version, doctor: doctor.text,
    warning: about.warning, failure: about.failure,
  }, userIdentity());
}

/** Builds the report under a cancellable progress notification; cancelling still yields what is known so far. */
function collect(h: DiagnosticsHost, about: WarningFacts): Thenable<string> {
  const options = { location: vscode.ProgressLocation.Notification, title: diagnosticsCollecting(), cancellable: true };
  return vscode.window.withProgress(options, async (_progress, cancel) => {
    const token = new Token();
    cancel.onCancellationRequested(() => token.cancel());
    const limit = deadline(token, DIAGNOSTICS_TIMEOUT_MS);
    try { return await report(h, about, token); } finally { limit.done(); }
  });
}

/** Every outcome is visible: a confirmation once the clipboard holds the text, otherwise an error. */
export async function copyDiagnostics(h: DiagnosticsHost, about: WarningFacts = {}): Promise<void> {
  try {
    await vscode.env.clipboard.writeText(await collect(h, about));
  } catch (e) {
    void vscode.window.showErrorMessage(diagnosticsCopyFailed(redact(reason(e), userIdentity())));
    return;
  }
  // Not awaited: the confirmation needs no answer.
  void vscode.window.showInformationMessage(diagnosticsCopied());
}

/** Registers the internal command the warning buttons run. */
export function registerCopyDiagnostics(h: DiagnosticsHost): vscode.Disposable {
  return vscode.commands.registerCommand(COPY_DIAGNOSTICS_COMMAND, (about?: WarningFacts) => copyDiagnostics(h, about));
}
