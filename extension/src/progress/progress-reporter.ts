/** VS Code progress surfaces for a ScanService: cancellable notification + status-bar item. */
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
    this.status.command = 'saropaScanner.openExecution';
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
    if (s.error) { this.status.text = '$(error) Saropa: failed'; this.status.tooltip = s.error; }
    else if (s.cancelled) { this.status.text = '$(circle-slash) Saropa: cancelled'; this.status.tooltip = 'Scan cancelled.'; }
    else { this.idle(); }
    this.status.show();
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
    this.status.tooltip = `${describeProgress(s)}\n${s.file}\nClick to open the Execution screen.`;
    this.status.show();
    if (this.notification) {
      const inc = progressIncrement(this.lastPct, s);
      this.lastPct += inc;
      this.notification.report({ message: s.file ? `${describeProgress(s)} - ${s.file}` : describeProgress(s), increment: inc });
    }
  }

  idle(): void {
    const n = this.findingCount();
    this.status.text = n > 0 ? `$(search) Saropa: ${n}` : '$(search) Saropa: idle';
    this.status.tooltip = `${n} finding(s). Click to open the Execution screen.`;
    this.status.show();
  }

  dispose(): void { this.sub(); this.update.cancel(); this.release?.(); this.status.dispose(); }
}
