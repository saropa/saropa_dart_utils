/**
 * VS Code progress surfaces for a ScanService: a cancellable `withProgress` notification plus a transient
 * status bar item. The item shows only while a run is active or when findings exist; it is hidden when clean.
 */
import * as vscode from 'vscode';
import { ScanService } from '../scan/scan-service';
import { throttle } from '../scan/safeguards';
import { ProgressState, describeProgress, percent, progressIncrement } from './progress-state';

const TITLES = { scan: 'Saropa Scanner: scanning', fix: 'Saropa Scanner: fixing', dupes: 'Saropa Scanner: finding duplicates' };

export class ProgressReporter implements vscode.Disposable {
  private readonly status: vscode.StatusBarItem;
  private release: (() => void) | undefined;
  private lastPct = 0;
  private notification: vscode.Progress<{ message?: string; increment?: number }> | undefined;
  private readonly sub: () => void;
  private readonly update = throttle((s: ProgressState) => this.render(s), 100);

  constructor(private readonly service: ScanService, private readonly findingCount: () => number) {
    this.status = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 50);
    this.status.command = 'saropaScanner.openReport';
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

  /** Not running: show the finding count when there is any, otherwise hide the item. */
  idle(): void {
    const n = this.findingCount();
    if (n <= 0) { this.status.hide(); return; }
    this.status.text = `$(search) Saropa: ${n}`;
    const hidden = this.service.progress.summary?.hidden;
    const note = typeof hidden === 'number' && hidden > 0 ? ` (${hidden} more hidden below the confidence threshold)` : '';
    this.status.tooltip = `${n} finding(s)${note}. Click to open the Report.`;
    this.status.show();
  }

  dispose(): void { this.sub(); this.update.cancel(); this.release?.(); this.status.dispose(); }
}
