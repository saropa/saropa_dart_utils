/** Command registration (all ids use the `saropaUtils.` prefix). */
import * as vscode from 'vscode';
import { handleUntrusted } from './core/trust-prompt';
import { Token } from './core/cancel-token';
import { findingToDiagnostic, safetyAllowed } from './core/mapping';
import { resolveInsideWorkspace } from './core/safe-path';
import { LOG_DIR, reportPath } from './core/run-log';
import { CATALOG_NOT_REGENERATED } from './core/scanner-client';
import { FindingStore } from './core/store';
import { Finding, ScanCancelledError, ScannerClient } from './core/types';
import { formatDoctor, parseDoctor } from './core/doctor';
import { getSettings } from './core/vscode-settings';
import { buildWorkspaceEdit, toVsRange } from './diagnostics/actions';
import { PICKABLE_MODES, GroupMode } from './diagnostics/group-by';
import { CliManager } from './cli/cli-manager';
import { catalogNotRegenerated, catalogRefreshed, catalogRefreshFailed } from './cli/scanner-notices';
import { registerVersionCommands } from './versions/version-commands';
import { VersionSync } from './versions/version-sync';
import { formatVersionLine } from './versions/version-info';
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
  tree: FindingsTree; versions: VersionSync; cli: CliManager; opportunities: () => number;
}

export const GROUP_KEY = 'saropaUtils.groupBy';
const GROUP_LABELS: Record<GroupMode, string> = { util: 'Util member / repeated-code cluster', rule: 'Rule', folder: 'Folder', kind: 'Kind', cluster: 'Duplicate cluster' };
const Q = { queue: true } as const;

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

/**
 * "Refresh Catalog". With no library source nothing is regenerated, and saying "refreshed" there would be false: the marker
 * line is replaced by the localized notice, both on screen and above the catalog summary in the output channel.
 */
async function refreshCatalog(d: CommandDeps): Promise<void> {
  try {
    const out = await d.client.refreshCatalog(d.root(), new Token());
    const kept = out.startsWith(CATALOG_NOT_REGENERATED);
    const notice = kept ? catalogNotRegenerated() : catalogRefreshed();
    d.output.appendLine(kept ? `${notice}${out.slice(CATALOG_NOT_REGENERATED.length)}` : out);
    void vscode.window.showInformationMessage(notice);
  } catch (e) {
    // The trust prompt already explains an untrusted refusal; a second toast would be noise.
    if (handleUntrusted(e)) { return; }
    // Anything can be thrown, so a non-Error is stringified; the surrounding sentence comes from the localized notice.
    void vscode.window.showErrorMessage(catalogRefreshFailed(e instanceof Error ? e.message : String(e)));
  }
}

export function registerCommands(d: CommandDeps): void {
  const reg = (id: string, fn: (...a: never[]) => unknown): void => {
    d.ctx.subscriptions.push(vscode.commands.registerCommand(`saropaUtils.${id}`, fn as (...a: unknown[]) => unknown));
  };
  // Explicit commands queue behind a running scan (one scan at a time per window); both analyses are first-class.
  reg('findOpportunities', () => d.service.run('scan', undefined, Q));
  reg('runDupes', () => d.service.run('dupes', undefined, Q));
  reg('scanWorkspace', async () => {
    await d.service.run('scan', undefined, Q);
    const p = d.service.progress;
    if (!p.error && !p.cancelled) { await d.service.run('dupes', undefined, Q); }
  });
  reg('scanFile', (arg?: unknown) => {
    const f = pickFile(arg) ?? pickFile(vscode.window.activeTextEditor?.document.uri);
    return f ? d.service.run('scan', f, Q) : undefined;
  });
  reg('cancel', () => d.service.cancel());
  reg('openSettings', () => vscode.commands.executeCommand('workbench.action.openSettings', `@ext:${EXTENSION_ID}`));
  reg('groupBy', async () => {
    const picked = await vscode.window.showQuickPick(
      PICKABLE_MODES.map((m) => ({ label: GROUP_LABELS[m], description: m === d.tree.groupMode ? 'current' : undefined, mode: m })),
      { title: 'Saropa Utils: group findings by' });
    if (!picked) { return; }
    d.tree.setMode(picked.mode);
    void d.ctx.workspaceState.update(GROUP_KEY, picked.mode);
  });
  reg('openReport', () => openReportPanel(d.ctx, d.store, d.onChange, async () => ({
    versionLine: formatVersionLine(d.versions.current), cliLine: await d.cli.describe(), installed: d.versions.current.installedVersion })));
  reg('excludeAdd', (uri?: vscode.Uri, all?: vscode.Uri[]) => excludeAddCommand(d.excludes, uri, all));
  reg('excludeList', () => excludeEditCommand(d.excludes));
  reg('fixFinding', async (arg?: unknown) => {
    const f = pickFinding(d.store, arg);
    if (!f?.fix) { void vscode.window.showInformationMessage('Saropa Utils: that finding has no available fix.'); return; }
    if (await vscode.workspace.applyEdit(await buildWorkspaceEdit(d.root(), [f]))) {
      await vscode.workspace.saveAll(false);
      void d.service.run('scan', f.file, Q);
    }
  });
  reg('fixAllSafe', async () => {
    const max = getSettings().safetyLevel;
    const fixable = d.store.all().filter((f) => f.fix && safetyAllowed(f.fix.safety, max));
    if (!fixable.length) { void vscode.window.showInformationMessage('Saropa Utils: no safe fixes available.'); return; }
    if (await vscode.workspace.applyEdit(await buildWorkspaceEdit(d.root(), fixable))) {
      await vscode.workspace.saveAll(false);
      void d.service.run('scan', undefined, Q);
    }
  });
  reg('openHtmlReport', async () => {
    if (!vscode.workspace.isTrusted) { void vscode.window.showWarningMessage('Saropa Utils: trust this workspace to open its HTML report.', 'Manage Workspace Trust').then((c) => { if (c) { void vscode.commands.executeCommand('workbench.trust.manage'); } }); return; }
    const p = reportPath(d.root());
    if (p) { await vscode.env.openExternal(vscode.Uri.file(p)); return; }
    void vscode.window.showInformationMessage('No HTML report found in .saropa_scan/. Run the CLI with --format html.');
  });
  reg('showRunLog', async () => {
    try { await vscode.window.showTextDocument(vscode.Uri.file(resolveInsideWorkspace(d.root(), `${LOG_DIR}/run.log`) ?? '')); } catch { d.output.show(); }
  });
  reg('refreshCatalog', () => refreshCatalog(d));
  reg('doctor', async () => {
    const root = d.root();
    if (!root) { void vscode.window.showWarningMessage('Saropa Utils: open a workspace folder first.'); return; }
    try {
      const raw = await d.client.doctor(root, new Token());
      const report = parseDoctor(raw);
      d.output.appendLine(`${formatVersionLine(await d.versions.refresh())}\n${await d.cli.describe()}`);
      d.output.appendLine(report ? formatDoctor(report) : raw);
      d.output.show(true);
      if (report && !report.ok) { void vscode.window.showWarningMessage(`Saropa Utils doctor: ${report.blockers} blocker(s). See the output channel.`); }
    } catch (e) {
      if (e instanceof ScanCancelledError || handleUntrusted(e)) { return; }
      void vscode.window.showErrorMessage(`Saropa Utils doctor failed: ${e instanceof Error ? e.message : String(e)}`);
    }
  });
  reg('explainFinding', async (arg?: unknown) => {
    const root = d.root();
    const f = pickFinding(d.store, arg);
    const ed = vscode.window.activeTextEditor;
    // From the tree/lightbulb: the finding's own position; from the command palette: the cursor line of the active file.
    const target = f ? `${f.file}:${f.range.startLine}`
      : ed && root ? `${vscode.workspace.asRelativePath(ed.document.uri, false)}:${ed.selection.active.line + 1}` : undefined;
    if (!root || !target) { void vscode.window.showInformationMessage('Saropa Utils: select a finding or place the cursor in a Dart file.'); return; }
    try {
      d.output.appendLine(`explain ${target}\n${await d.client.explain(root, target, new Token())}`);
      d.output.show(true);
    } catch (e) {
      if (e instanceof ScanCancelledError) { return; }
      void vscode.window.showErrorMessage(`Saropa Utils explain failed: ${e instanceof Error ? e.message : String(e)}`);
    }
  });
  reg('revealFinding', async (arg?: unknown) => {
    const f = pickFinding(d.store, arg);
    if (!f) { void vscode.window.showWarningMessage('Saropa Utils: finding not found (run a scan first).'); return; }
    const real = resolveInsideWorkspace(d.root(), f.file);
    if (!real) { void vscode.window.showWarningMessage('Saropa Utils: refused to open a path outside the workspace.'); return; }
    const ed = await vscode.window.showTextDocument(vscode.Uri.file(real));
    const rg = toVsRange(findingToDiagnostic(f).range);
    ed.selection = new vscode.Selection(rg.start, rg.end); ed.revealRange(rg);
  });
  registerVersionCommands(d, reg);
}
