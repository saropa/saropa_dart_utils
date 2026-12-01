/** Command registration (all ids use the `saropaScanner.` prefix). */
import * as vscode from 'vscode';
import { openConfigPanel, refreshConfigPanel } from './config-screen/config-panel';
import { Token } from './core/cancel-token';
import { findingToDiagnostic, safetyAllowed } from './core/mapping';
import { resolveInsideWorkspace } from './core/safe-path';
import { LOG_DIR, reportPath } from './core/run-log';
import { FindingStore } from './core/store';
import { Finding, ScannerClient } from './core/types';
import { getSettings } from './core/vscode-settings';
import { buildWorkspaceEdit, toVsRange } from './diagnostics/actions';
import { openExecutionPanel } from './execution/execution-panel';
import { excludeAddCommand } from './exclude/exclude-commands';
import { ExcludeService } from './exclude/exclude-service';
import { openReportPanel } from './report/report-panel';
import { ScanService } from './scan/scan-service';
import { WorkspaceFiles } from './scan/workspace-files';

export interface CommandDeps {
  ctx: vscode.ExtensionContext; service: ScanService; store: FindingStore; excludes: ExcludeService;
  files: WorkspaceFiles; client: ScannerClient; output: vscode.OutputChannel; root: () => string;
  onChange: (cb: () => void) => () => void; publish: () => void;
}

export function registerCommands(d: CommandDeps): void {
  const reg = (id: string, fn: (...a: never[]) => unknown): void => {
    d.ctx.subscriptions.push(vscode.commands.registerCommand(`saropaScanner.${id}`, fn as (...a: unknown[]) => unknown));
  };
  reg('scanWorkspace', () => d.service.run('scan'));
  reg('runDupes', () => d.service.run('dupes'));
  reg('scanFile', (uri?: vscode.Uri) => {
    const u = uri ?? vscode.window.activeTextEditor?.document.uri;
    return u ? d.service.run('scan', vscode.workspace.asRelativePath(u, false)) : undefined;
  });
  reg('cancel', () => d.service.cancel());
  reg('openConfig', () => openConfigPanel(d.ctx, d.excludes, d.files));
  reg('openExecution', () => openExecutionPanel(d.ctx, d.service, () => d.store.count(), d.client));
  reg('openReport', () => openReportPanel(d.ctx, d.store, d.onChange));
  reg('excludeAdd', async (uri?: vscode.Uri, all?: vscode.Uri[]) => {
    if (await excludeAddCommand(d.excludes, uri, all) > 0) { refreshConfigPanel(); }
  });
  reg('fixAllSafe', async () => {
    const max = getSettings().safetyLevel;
    const fixable = d.store.all().filter((f) => f.fix && safetyAllowed(f.fix.safety, max));
    if (!fixable.length) { void vscode.window.showInformationMessage('Saropa Scanner: no safe fixes available.'); return; }
    if (await vscode.workspace.applyEdit(await buildWorkspaceEdit(d.root(), fixable))) {
      await vscode.workspace.saveAll(false);
      void d.service.run('scan');
    }
  });
  reg('openHtmlReport', async () => {
    if (!vscode.workspace.isTrusted) { void vscode.window.showWarningMessage('Saropa Scanner: trust this workspace to open its HTML report.', 'Manage Workspace Trust').then((c) => { if (c) { void vscode.commands.executeCommand('workbench.trust.manage'); } }); return; }
    const p = reportPath(d.root());
    if (p) { await vscode.env.openExternal(vscode.Uri.file(p)); return; }
    void vscode.window.showInformationMessage('No HTML report found in .saropa_scan/. Run the CLI with --format html.');
  });
  reg('showRunLog', async () => {
    try { await vscode.window.showTextDocument(vscode.Uri.file(resolveInsideWorkspace(d.root(), `${LOG_DIR}/run.log`) ?? '')); } catch { d.output.show(); }
  });
  reg('refreshCatalog', async () => {
    try { d.output.appendLine(await d.client.refreshCatalog(d.root(), new Token())); void vscode.window.showInformationMessage('Saropa catalog refreshed.'); }
    catch (e) { void vscode.window.showErrorMessage(`Catalog refresh failed: ${e instanceof Error ? e.message : String(e)}`); }
  });
  reg('revealFinding', async (f: Finding) => {
    const real = resolveInsideWorkspace(d.root(), f.file);
    if (!real) { void vscode.window.showWarningMessage('Saropa Scanner: refused to open a path outside the workspace.'); return; }
    const ed = await vscode.window.showTextDocument(vscode.Uri.file(real));
    const rg = toVsRange(findingToDiagnostic(f).range);
    ed.selection = new vscode.Selection(rg.start, rg.end); ed.revealRange(rg);
  });
}
