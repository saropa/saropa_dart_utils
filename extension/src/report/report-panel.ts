/** Report screen panel wiring (vscode side): model from the store, history from disk, export to .saropa_scan/exports. */
import * as fs from 'fs/promises';
import * as path from 'path';
import * as vscode from 'vscode';
import { resolveInsideWorkspace } from '../core/safe-path';
import { FindingStore } from '../core/store';
import { getSettings, workspaceRoot } from '../core/vscode-settings';
import { ScreenDef, ScreenPanel } from '../webview/screen-panel';
import { readTrend } from './history';
import { exportReport } from './report-export';
import { ReportController, ReportOut } from './report-messages';
import { buildReportHtml } from './report-html';
import { buildReport } from './report-model';

export const REPORT_VIEW_TYPE = 'saropaScanner.report';

export function openReportPanel(ctx: vscode.ExtensionContext, store: FindingStore, onChange: (cb: () => void) => () => void): void {
  const model = async (filter: Parameters<typeof buildReport>[1]): Promise<ReturnType<typeof buildReport>> =>
    buildReport(store.all(), filter, getSettings().lowPriorityGlobs, await readTrend(workspaceRoot()));
  const controller = new ReportController({
    model,
    open: async (file, line, col) => {
      const real = resolveInsideWorkspace(workspaceRoot(), file);
      if (!real) { void vscode.window.showWarningMessage('Saropa Scanner: refused to open a path outside the workspace.'); return; }
      const ed = await vscode.window.showTextDocument(vscode.Uri.file(real));
      const pos = new vscode.Position(line - 1, col - 1);
      ed.selection = new vscode.Selection(pos, pos);
      ed.revealRange(new vscode.Range(pos, pos), vscode.TextEditorRevealType.InCenter);
    },
    export: async (format, filter) => {
      const dir = path.join(workspaceRoot(), '.saropa_scan', 'exports');
      await fs.mkdir(dir, { recursive: true });
      const file = path.join(dir, `report-${new Date().toISOString().replace(/[:.]/g, '-')}.${format}`);
      await fs.writeFile(file, exportReport(format, await model(filter)));
      void vscode.window.showTextDocument(vscode.Uri.file(file));
      return file;
    },
  });
  let unsub: (() => void) | undefined;
  const def: ScreenDef = {
    viewType: REPORT_VIEW_TYPE,
    title: 'Saropa Scanner: Report',
    html: buildReportHtml,
    onMessage: async (m, post) => {
      const p = post as (o: ReportOut) => void;
      if (!unsub) { unsub = onChange(() => { void controller.refresh(p); }); }
      await controller.handle(m, p);
    },
    onDispose: () => { unsub?.(); unsub = undefined; },
  };
  ScreenPanel.createOrShow(def, ctx.extensionUri);
}
