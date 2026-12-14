/** One `--version` launch of a scanner, with its time limit; shared by the binary check and the `dart run` fallback check. */
import { VERSION_LINE } from '../core/self-check';
import { CliResolution } from './cli-discovery';
import { execStreaming } from './cli-node';

/** Limit on `--version`; generous because antivirus may hold a new binary on its first launch. */
export const VERIFY_TIMEOUT_MS = 60_000;

/** When to give up: after `limitMs`, or as soon as `cancelled` says so. */
export interface LaunchWatch { limitMs: number; cancelled?(): boolean }

/** What is launched: a discovery result, or the fallback command, which has an executable and leading args too. */
export type LaunchTarget = Partial<CliResolution> & Pick<CliResolution, 'args'>;

/** Launches `--version`, which reads nothing from the project. Resolves with why the scanner does not run, or undefined. */
export async function launchFailure(r: LaunchTarget, cwd: string, watch: LaunchWatch = { limitMs: VERIFY_TIMEOUT_MS }): Promise<string | undefined> {
  const end = Date.now() + watch.limitMs;
  const stop = (): boolean => Date.now() >= end || watch.cancelled?.() === true;
  try {
    // Options object (see ExecStreamingOptions): output lines are discarded, `stop` enforces the verify deadline.
    const out = await execStreaming({ exe: r.exe ?? '', args: [...r.args, '--version'], cwd, onLine: () => undefined, isCancelled: stop });
    if (out.code === 0 && VERSION_LINE.test(out.output)) { return undefined; }
    if (Date.now() >= end) { return `--version gave no answer within ${watch.limitMs} ms`; }
    return `--version exited with code ${out.code}: ${out.output.trim() || '(no output)'}`;
  } catch (e) {
    // Some refusals (access denied on Windows, for one) are thrown by spawn itself instead of arriving as an event.
    return e instanceof Error ? e.message : String(e);
  }
}
