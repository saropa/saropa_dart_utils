/** Time limits for scanner work that may never settle on its own, such as a hung scanner or a dialog nobody answers (pure). */
import { Token } from './cancel-token';
import { CancelToken, ScanCancelledError } from './types';

/**
 * `work`, or a ScanCancelledError as soon as `token` is cancelled. Cancelling a token only kills a spawned process; work still
 * waiting for something else (discovery, a dialog) would ignore it, so the wait itself has to be abandoned here.
 */
export function untilCancelled<T>(token: CancelToken, work: Promise<T>): Promise<T> {
  const cancelled = new Promise<never>((_resolve, reject) => { token.onCancel(() => reject(new ScanCancelledError())); });
  // `work` is listed first so an answer that is already there wins over a cancel that arrived at the same time.
  return Promise.race([work, cancelled]);
}

/** The time limit ran out. Deliberately not a ScanCancelledError: nobody asked to stop, the work simply did not answer. */
export class TimeLimitError extends Error {
  constructor(ms: number) { super(`no answer within ${ms} ms`); this.name = 'TimeLimitError'; }
}

/**
 * One call with a time limit: TimeLimitError when it runs out, ScanCancelledError when cancelled before that. `live` lets the
 * owner cancel it early, so shutdown is not mistaken for a broken scanner.
 */
export async function within<T>(live: Set<Token>, ms: number, call: (t: Token) => Promise<T>): Promise<T> {
  const token = new Token();
  live.add(token);
  // Records who cancelled first: the token alone cannot tell the limit from the owner.
  let expired = false;
  const timer = setTimeout(() => { expired = !token.cancelled; token.cancel(); }, ms);
  try {
    return await untilCancelled(token, call(token));
  } catch (e) {
    throw expired ? new TimeLimitError(ms) : e;
  } finally {
    // Cleared on every path: a leftover timer would hold the extension host's event loop for the whole limit.
    clearTimeout(timer);
    live.delete(token);
  }
}
