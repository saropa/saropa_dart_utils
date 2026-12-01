/**
 * Save-triggered scans yield to a busy machine (pure; timers and the busy check are injected). While busy, saved files
 * wait (most recent 20, de-duplicated) and the status bar says why; when the machine settles they run one at a time.
 * Explicit commands never go through this gate.
 */
import { BusyVerdict } from '../cli/policy';

export interface GateDeps {
  verdict(): BusyVerdict;
  run(file: string): Promise<void>;
  /** Status-bar hint; undefined clears it. */
  hint(text: string | undefined): void;
  setTimer(fn: () => void, ms: number): unknown;
  clearTimer(t: unknown): void;
  recheckMs?: number;
}

export const MAX_PENDING = 20;
export const WAITING_HINT = 'Saropa Utils: waiting for the machine to settle';

export class SaveScanGate {
  private pending: string[] = [];
  private timer: unknown;
  private draining = false;
  constructor(private readonly d: GateDeps) {}

  get waiting(): readonly string[] { return this.pending; }

  request(file: string): void {
    const v = this.d.verdict();
    if (!v.busy && this.pending.length === 0 && !this.draining) { void this.d.run(file); return; }
    this.pending = [...this.pending.filter((f) => f !== file), file].slice(-MAX_PENDING);
    this.d.hint(WAITING_HINT);
    this.schedule();
  }

  private schedule(): void {
    if (this.timer !== undefined) { return; }
    this.timer = this.d.setTimer(() => { this.timer = undefined; void this.drain(); }, this.d.recheckMs ?? 20_000);
  }

  private async drain(): Promise<void> {
    if (this.draining) { return; }
    this.draining = true;
    try {
      while (this.pending.length > 0) {
        if (this.d.verdict().busy) { this.schedule(); return; }
        const file = this.pending.shift() as string;
        await this.d.run(file);
      }
      this.d.hint(undefined);
    } finally { this.draining = false; }
  }

  dispose(): void { if (this.timer !== undefined) { this.d.clearTimer(this.timer); } this.timer = undefined; this.pending = []; this.d.hint(undefined); }
}
