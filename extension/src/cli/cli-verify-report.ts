/** How a failed scanner check is reported, shared by the binary check and the `dart run` fallback check. */
import { warnBuildFailed } from './scanner-warning';

/** Where the failure is logged, and how "Show Log" reveals it. */
export interface VerifyHost { log(line: string): void; showLog(): void }

/** Shows a setup warning without "Set Up". Not awaited: the command must not stay open until the notification is answered. */
export function refuse(text: string, failure: string, h: VerifyHost): false {
  h.log(`cli setup: ${failure}`);
  void warnBuildFailed(text, failure, () => h.showLog());
  return false;
}
