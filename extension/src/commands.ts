/** Command registration (all ids use the `saropaScanner.` prefix). */
import * as vscode from 'vscode';
import { Token } from './core/cancel-token';
import { findingToDiagnostic, safetyAllowed } from './core/mapping';
import { resolveInsideWorkspace } from './core/safe-path';
import { LOG_DIR, reportPath } from './core/run-log';
import { FindingStore } from './core/store';
import { Finding, ScanCancelledError, ScannerClient } from './core/types';
import { formatDoctor, parseDoctor } from './core/doctor';
import { getSettings } from './core/vscode-settings';
import { buildWorkspaceEdit, toVsRange } from './diagnostics/actions';
import { GROUP_MODES, GroupMode } from './diagnostics/group-by';
import { FindingsTree } from './diagnostics/tree';
import { EXTENSION_ID, findingId } from './core/ids';
import { excludeAddCommand, excludeEditCommand } from './exclude/exclude-commands';
import { ExcludeService } from './exclude/exclude-service';
import { openReportPanel } from './report/report-panel';
import { ScanService } from './scan/scan-service';

export interface CommandDeps {
  ctx: vscode.ExtensionContext; service: ScanService; store: FindingStore; excludes: ExcludeService;
  client: ScannerClient; output: vscode.OutputChannel; root: () => string;
  onChange: (cb: () => void) => () => void; publish: () => void;
  tree: FindingsTree;
}

export const GROUP_KEY = 'saropaScanner.groupBy';
const GROUP_LABELS: Record<GroupMode, string> = { rule: 'Rule', folder: 'Folder', kind: 'Kind', cluster: 'Duplicate cluster' };

/** A finding argument: the tree passes a Finding, other extensions pass `{ id }` (or the bare id string). */
function pickFinding(store: FindingStore, arg: unknown): Finding | undefined {
  const id = typeof arg === 'string' ? arg : arg && typeof arg === 'object' ? (arg as { id?: unknown }).id : undefined;
  if (typeof id === 'string') { return store.all().find((f) => findingId(f) === id); }
  return arg && typeof arg === 'object' && 'range' in arg ? (arg as Finding) : undefined;
}

/** A file argument: a Uri, `{ uri }`, or a workspace-relative path string. */
function pickFile(arg: unknown): string | undefined {
  const raw = arg && typeof arg === 'object' && 'uri' in arg && !('fsPath' in arg) ? (arg as { uri: unknown }).uri : arg;
  if (typeof raw === 'string') { return raw || undefined; }
  return raw instanceof vscode.Uri ? vscode.workspace.asRelativePath(raw, false) : undefined;
}

export function registerCommands(d: CommandDeps): void {
  const reg = (id: string, fn: (...a: never[]) => unknown): void => {
    d.ctx.subscriptions.push(vscode.commands.registerCommand(`saropaScanner.${id}`, fn as (...a: unknown[]) => unknown));
  };
  reg('scanWorkspace', () => d.service.run('scan'));
  reg('runDupes', () => d.service.run('dupes'));
  reg('scanFile', (arg?: unknown) => {
    const f = pickFile(arg) ?? pickFile(vscode.window.activeTextEditor?.document.uri);
    return f ? d.service.run('scan', f) : undefined;
  });
  reg('cancel', () => d.service.cancel());
  reg('openSettings', () => vscode.commands.executeCommand('workbench.action.openSettings', `@ext:${EXTENSION_ID}`));
  reg('groupBy', async () => {
    const picked = await vscode.window.showQuickPick(
      GROUP_MODES.map((m) => ({ label: GROUP_LABELS[m], description: m === d.tree.groupMode ? 'current' : undefined, mode: m })),
      { title: 'Saropa Scanner: group findings by' });
    if (!picked) { return; }
    d.tree.setMode(picked.mode);
    void d.ctx.workspaceState.update(GROUP_KEY, picked.mode);
  });
  reg('openReport', () => openReportPanel(d.ctx, d.store, d.onChange));
  reg('excludeAdd', (uri?: vscode.Uri, all?: vscode.Uri[]) => excludeAddCommand(d.excludes, uri, all));
  reg('excludeList', () => excludeEditCommand(d.excludes));
  reg('fixFinding', async (arg?: unknown) => {
    const f = pickFinding(d.store, arg);
    if (!f?.fix) { void vscode.window.showInformationMessage('Saropa Scanner: that finding has no available fix.'); return; }
    if (await vscode.workspace.applyEdit(await buildWorkspaceEdit(d.root(), [f]))) {
      await vscode.workspace.saveAll(false);
      void d.service.run('scan', f.file);
    }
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
  reg('doctor', async () => {
    const root = d.root();
    if (!root) { void vscode.window.showWarningMessage('Saropa Scanner: open a workspace folder first.'); return; }
    try {
      const raw = await d.client.doctor(root, new Token());
      const report = parseDoctor(raw);
      d.output.appendLine(report ? formatDoctor(report) : raw);
      d.output.show(true);
      if (report && !report.ok) { void vscode.window.showWarningMessage(`Saropa Scanner doctor: ${report.blockers} blocker(s). See the output channel.`); }
    } catch (e) {
      if (e instanceof ScanCancelledError) { return; }
      void vscode.window.showErrorMessage(`Saropa Scanner doctor failed: ${e instanceof Error ? e.message : String(e)}`);
    }
  });
  reg('explainFinding', async (arg?: unknown) => {
    const root = d.root();
    const f = pickFinding(d.store, arg);
    const ed = vscode.window.activeTextEditor;
    // From the tree/lightbulb: the finding's own position; from the command palette: the cursor line of the active file.
    const target = f ? `${f.file}:${f.range.startLine}`
      : ed && root ? `${vscode.workspace.asRelativePath(ed.document.uri, false)}:${ed.selection.active.line + 1}` : undefined;
    if (!root || !target) { void vscode.window.showInformationMessage('Saropa Scanner: select a finding or place the cursor in a Dart file.'); return; }
    try {
      d.output.appendLine(`explain ${target}\n${await d.client.explain(root, target, new Token())}`);
      d.output.show(true);
    } catch (e) {
      if (e instanceof ScanCancelledError) { return; }
      void vscode.window.showErrorMessage(`Saropa Scanner explain failed: ${e instanceof Error ? e.message : String(e)}`);
    }
  });
  reg('revealFinding', async (arg?: unknown) => {
    const f = pickFinding(d.store, arg);
    if (!f) { void vscode.window.showWarningMessage('Saropa Scanner: finding not found (run a scan first).'); return; }
    const real = resolveInsideWorkspace(d.root(), f.file);
    if (!real) { void vscode.window.showWarningMessage('Saropa Scanner: refused to open a path outside the workspace.'); return; }
    const ed = await vscode.window.showTextDocument(vscode.Uri.file(real));
    const rg = toVsRange(findingToDiagnostic(f).range);
    ed.selection = new vscode.Selection(rg.start, rg.end); ed.revealRange(rg);
  });
}
