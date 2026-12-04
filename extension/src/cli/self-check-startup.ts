/** vscode side of the startup self-check (core/self-check.ts): runs it in the background after activation and on trust grant. */
import { randomUUID } from 'crypto';
import * as vscode from 'vscode';
import { TimeLimitError, within } from '../core/bounded';
import { Token } from '../core/cancel-token';
import { claimLock } from '../core/claim-lock';
import { SelfCheckDeps, runSelfCheck } from '../core/self-check';
import { SelfCheckStore, selfCheckStore } from '../core/self-check-memory';
import { ScanCancelledError, ScannerClient } from '../core/types';
import { CliManager } from './cli-manager';
import { selfCheckFailed } from './scanner-notices';
import { warnWithScannerActions } from './scanner-warning';

/** `dart run` may resolve and compile first, so the limit is generous; hitting it counts as a failed attempt. */
export const SELF_CHECK_TIMEOUT_MS = 120_000;
/** Limit on waiting for discovery, which includes a first build and any consent dialog; hitting it leaves the question open. */
export const SELF_CHECK_DISCOVERY_MS = 10 * 60_000;

export interface SelfCheckHost {
  ctx: vscode.ExtensionContext;
  cli: Pick<CliManager, 'pending' | 'setupProblemShown'>;
  client: Pick<ScannerClient, 'doctor' | 'version'>;
  root(): string;
  log(line: string): void;
}

/** What one window keeps for its check: the cancellable calls, the shared memory, and whether it is shutting down. */
interface Session { live: Set<Token>; store: SelfCheckStore; stopped: boolean }

/** The key under which answers, failures and claims are filed. */
const extensionVersion = (h: SelfCheckHost): string => String(h.ctx.extension.packageJSON?.version ?? '');

/** The same gates every scan has: nothing is spawned without trust, and doctor needs a folder to look at. */
function blocker(root: string, s: Session): string | undefined {
  // Checked first: a call started after dispose() would have nobody left to cancel it.
  if (s.stopped) { return 'the extension is shutting down'; }
  if (!vscode.workspace.isTrusted) { return 'the workspace is not trusted'; }
  return root ? undefined : 'no workspace folder is open';
}

/** The discovery already under way, with a time limit; undefined when none has started. */
function discovery(h: SelfCheckHost, s: Session): Promise<unknown> | undefined {
  const pending = h.cli.pending();
  return pending && within(s.live, SELF_CHECK_DISCOVERY_MS, () => pending);
}

/** One scanner call, time limited. Refused once shutting down: nothing would be left to cancel a process started then. */
async function bounded(h: SelfCheckHost, s: Session, call: (t: Token) => Promise<string>): Promise<string> {
  if (s.stopped) { throw new ScanCancelledError(); }
  const discovered = h.cli.pending();
  try {
    return await within(s.live, SELF_CHECK_TIMEOUT_MS, call);
  } catch (e) {
    // A scanner call waits for discovery. One restarted meanwhile (a settings change) may sit behind a consent dialog, and that
    // silence is not the scanner's, so it is not counted.
    throw e instanceof TimeLimitError && h.cli.pending() !== discovered ? new ScanCancelledError() : e;
  }
}

/** The two scanner calls the check makes. */
function scannerCalls(h: SelfCheckHost, s: Session): Pick<SelfCheckDeps, 'doctor' | 'versionProbe'> {
  return {
    doctor: () => bounded(h, s, (t) => h.client.doctor(h.root(), t)),
    // A client without the probe (a test or host override) answers nothing, so the doctor verdict stands.
    versionProbe: () => bounded(h, s, async (t) => (await h.client.version?.(h.root(), t)) ?? ''),
  };
}

/** Binds the pure check to this window: settings of the host, time limits and the warning. */
function deps(h: SelfCheckHost, s: Session): SelfCheckDeps {
  return {
    ...scannerCalls(h, s),
    version: extensionVersion(h),
    store: s.store,
    blocker: () => blocker(h.root(), s),
    scannerReady: () => discovery(h, s),
    alreadyWarned: () => h.cli.setupProblemShown,
    // Not awaited: the notification stays open until answered.
    warn: (detail) => { void warnWithScannerActions(selfCheckFailed(), detail); },
    log: h.log,
  };
}

/** One per activation, with a random owner id so claims of different windows can be told apart. */
function session(h: SelfCheckHost): Session {
  const lock = claimLock({ dir: h.ctx.globalStorageUri.fsPath, version: extensionVersion(h), owner: randomUUID() });
  const window = { now: () => Date.now(), lock };
  return { live: new Set<Token>(), store: selfCheckStore(h.ctx.globalState, extensionVersion(h), window), stopped: false };
}

/** Cancels what is running and gives up the claim at once, so the next window need not wait for it to go stale. */
function stop(s: Session): void {
  s.stopped = true;
  s.live.forEach((t) => t.cancel());
  // Synchronous, so it is done before the extension host goes away; a claim that cannot be removed expires by itself.
  s.store.release();
}

/**
 * Starts the check without blocking the caller. Call after scanner discovery has been started (activation's status line does).
 * Trust granted later retries it; one run at a time, so the two triggers cannot warn twice.
 */
export function startSelfCheck(h: SelfCheckHost): vscode.Disposable {
  const s = session(h);
  let running: Promise<void> | undefined;
  const check = (): void => {
    running ??= runSelfCheck(deps(h, s))
      .catch((e: unknown) => h.log(`self-check failed: ${e instanceof Error ? e.message : String(e)}`))
      .finally(() => { running = undefined; });
  };
  check();
  const onTrust = vscode.workspace.onDidGrantWorkspaceTrust(check);
  return { dispose: () => { onTrust.dispose(); stop(s); } };
}
