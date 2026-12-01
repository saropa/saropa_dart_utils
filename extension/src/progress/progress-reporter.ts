/**
 * VS Code progress surfaces for a ScanService: a cancellable `withProgress` notification plus a transient
 * status bar item. The item shows only while a run is active or when findings exist; it is hidden when clean.
 */
import * as vscode from 'vscode';
import { ScanService } from '../scan/scan-service';
import { throttle } from '../scan/safeguards';
import { ProgressState, describeProgress, percent, progressIncrement } from './progress-state';

const TITLES = { scan: 'Saropa Utils: finding opportunities', fix: 'Saropa Utils: fixing', dupes: 'Saropa Utils: finding repeated code' };

export class ProgressReporter implements vscode.Disposable {
  private readonly status: vscode.StatusBarItem;
  private release: (() => void) | undefined;
  private lastPct = 0;
  private notification: vscode.Progress<{ message?: string; increment?: number }> | undefined;
  private readonly sub: () => void;
  private readonly update = throttle((s: ProgressState) => this.render(s), 100);

  private hintText: string | undefined;

  /** `counts`: utils opportunities and repeated-code clusters; `extra`: tooltip lines (CLI, versions). */
  constructor(private readonly service: ScanService, private readonly counts: () => { utils: number; repeated: number },
    private readonly extra: () => string = () => '') {
    this.status = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 50);
    this.status.command = 'saropaUtils.openReport';
    this.sub = service.onDidChange((s) => this.onState(s));
    this.idle();
  }

  private onState(s: ProgressState): void {
    if (s.running) {
      if (!this.release) { this.openNotification(s); }
      this.update(s);
      return;
    }
    this.update.cancel();
    this.release?.(); this.release = undefined; this.notification = undefined;
    this.idle();
  }

  private openNotification(s: ProgressState): void {
    this.lastPct = 0;
    void vscode.window.withProgress(
      { location: vscode.ProgressLocation.Notification, title: TITLES[s.action ?? 'scan'], cancellable: true },
      (progress, token) => new Promise<void>((resolve) => {
        this.notification = progress;
        this.release = resolve;
        token.onCancellationRequested(() => this.service.cancel());
      }));
  }

  private render(s: ProgressState): void {
    const p = percent(s);
    this.status.text = `$(sync~spin) Saropa: ${p === undefined ? s.phase : `${p}%`}`;
    this.status.tooltip = `${describeProgress(s)}\n${s.file}`;
    this.status.show();
    if (this.notification) {
      const inc = progressIncrement(this.lastPct, s);
      this.lastPct += inc;
      this.notification.report({ message: s.file ? `${describeProgress(s)} - ${s.file}` : describeProgress(s), increment: inc });
    }
  }

  /** Shows (or clears) a waiting hint while a save-triggered scan yields to a busy machine. */
  hint(text: string | undefined): void { this.hintText = text; if (!this.service.isRunning) { this.idle(); } }

  /** Not running: headline with both counts (`12 utils · 5 repeated`), or the waiting hint, or hidden when clean. */
  idle(): void {
    const { utils, repeated } = this.counts();
    const more = this.extra();
    if (this.hintText) {
      this.status.text = '$(watch) Saropa Utils: waiting';
      this.status.tooltip = `${this.hintText}\n${more}`.trim();
      this.status.show();
      return;
    }
    if (utils + repeated <= 0) { this.status.hide(); return; }
    this.status.text = `$(lightbulb) ${utils} utils \u00b7 ${repeated} repeated`;
    const hidden = this.service.progress.summary?.hidden;
    const note = typeof hidden === 'number' && hidden > 0 ? ` (${hidden} more hidden below the confidence threshold)` : '';
    this.status.tooltip = `${utils} opportunities to use saropa_dart_utils, ${repeated} repeated-code cluster(s)${note}. Click to open the Report.${more ? `\n${more}` : ''}`;
    this.status.show();
  }

  dispose(): void { this.sub(); this.update.cancel(); this.release?.(); this.status.dispose(); }
}
