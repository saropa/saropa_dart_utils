/** Minimal cancel token implementing the CancelToken contract (no vscode import). */
import { CancelToken } from './types';

export class Token implements CancelToken {
  cancelled = false;
  private cbs: (() => void)[] = [];
  onCancel(cb: () => void): void {
    if (this.cancelled) { cb(); return; }
    this.cbs.push(cb);
  }
  cancel(): void {
    if (this.cancelled) { return; }
    this.cancelled = true;
    this.cbs.forEach((c) => c());
    this.cbs = [];
  }
}
