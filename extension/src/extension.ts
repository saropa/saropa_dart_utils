import * as vscode from 'vscode';
import * as path from 'path';
import { buildWorkspaceEdit, ScanCodeActions, fileUri, toVsRange } from './actions';
import { debounce } from './cli';
import { filterFindings, findingToDiagnostic, safetyAllowed } from './mapping';
import { appendRunLog, logDir, reportPath, writeLastRun } from './runLog';
import { CliScannerClient } from './scannerClient';
import { FindingStore } from './store';
import { FindingsTree } from './tree';
import { CancelToken, Finding, Safety, ScannerClient } from './types';

class Token implements CancelToken {
  cancelled = false;
  private cbs: (() => void)[] = [];
  onCancel(cb: () => void): void { this.cbs.push(cb); }
  cancel(): void { this.cancelled = true; this.cbs.forEach((c) => c()); }
}

const cfg = (): vscode.WorkspaceConfiguration => vscode.workspace.getConfiguration('saropaScan');
const root = (): string => vscode.workspace.workspaceFolders?.[0]?.uri.fsPath ?? '';

export function activate(ctx: vscode.ExtensionContext, clientOverride?: ScannerClient): void {
  const client: ScannerClient = clientOverride ?? new CliScannerClient(() => ({
    command: cfg().get<string>('command', 'dart run saropa_scan:saropa_scan'),
    scannerPath: cfg().get<string>('scannerPath', ''),
  }));
  const store = new FindingStore();
  const diags = vscode.languages.createDiagnosticCollection('saropa_scan');
  const output = vscode.window.createOutputChannel('Saropa Scan');
  const status = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 50);
  status.command = 'saropaScan.scanWorkspace';
  const trees = [
    new FindingsTree(store, 'rule'),
    new FindingsTree(store, 'cluster'),
    new FindingsTree(store, 'rule'),
  ];
  let running: Token | undefined;

  const maxSafety = (): Safety => (cfg().get<string>('safetyLevel', 'safe') === 'review' ? 'review' : 'safe');
  const minConf = (): number => cfg().get<number>('minConfidence', 0.7);

  function publish(): void {
    diags.clear();
    for (const file of store.files()) {
      const list = store.forFile(file).map((f) => {
        const m = findingToDiagnostic(f);
        const d = new vscode.Diagnostic(toVsRange(m.range),
          m.message, m.severity === 'Warning' ? vscode.DiagnosticSeverity.Warning : vscode.DiagnosticSeverity.Information);
        d.code = m.code; d.source = m.source;
        d.relatedInformation = m.related.map((r) =>
          new vscode.DiagnosticRelatedInformation(new vscode.Location(fileUri(root(), r.file), toVsRange(r.range)), r.message));
        return d;
      });
      diags.set(fileUri(root(), file), list);
    }
    trees.forEach((t) => t.refresh());
    const n = store.count();
    status.text = `$(search) Saropa: ${n}`;
    status.tooltip = `${n} finding(s). Click to scan workspace.`;
    status.show();
  }

  async function scan(file?: string): Promise<void> {
    const r = root();
    if (!r) { void vscode.window.showWarningMessage('Saropa Scan: open a workspace folder first.'); return; }
    running?.cancel();
    const token = new Token();
    running = token;
    status.text = '$(sync~spin) Saropa: scanning...';
    status.show();
    appendRunLog(r, `scan start ${file ?? '<workspace>'}`);
    try {
      const res = await vscode.window.withProgress(
        { location: vscode.ProgressLocation.Window, title: 'Saropa Scan', cancellable: false },
        () => client.scan({
          workspaceRoot: r, file, minConfidence: minConf(),
          changedSince: cfg().get<string>('changedSince', '') || undefined,
          exclude: cfg().get<string[]>('exclude', []),
        }, token));
      if (token.cancelled) return;
      const fs = filterFindings(res.findings, minConf());
      if (file) store.replaceFile(path.relative(r, path.resolve(r, file)).split(path.sep).join('/'), fs);
      else store.setAll(fs);
      appendRunLog(r, `scan done: ${fs.length} finding(s), exit ${res.exitCode}`);
      if (!file) writeLastRun(r, store.all());
      publish();
    } catch (e) {
      if (token.cancelled) return;
      const msg = e instanceof Error ? e.message : String(e);
      output.appendLine(msg); appendRunLog(r, `scan error: ${msg}`);
      status.text = '$(error) Saropa: scan failed';
      void vscode.window.showErrorMessage(`Saropa Scan failed: ${msg}`, 'Show Log').then((c) => { if (c) output.show(); });
    } finally {
      if (running === token) running = undefined;
    }
  }

  const debounced = debounce((f: string) => { void scan(f); }, cfg().get<number>('scanOnSaveDebounceMs', 800));

  const reg = (id: string, fn: (...a: never[]) => unknown): void => {
    ctx.subscriptions.push(vscode.commands.registerCommand(id, fn as (...a: unknown[]) => unknown));
  };
  reg('saropaScan.scanWorkspace', () => scan());
  reg('saropaScan.scanFile', (uri?: vscode.Uri) => {
    const u = uri ?? vscode.window.activeTextEditor?.document.uri;
    return u ? scan(vscode.workspace.asRelativePath(u, false)) : undefined;
  });
  reg('saropaScan.cancel', () => { running?.cancel(); status.text = '$(circle-slash) Saropa: cancelled'; });
  reg('saropaScan.fixAllSafe', async () => {
    const fixable = store.all().filter((f) => f.fix && safetyAllowed(f.fix.safety, maxSafety()));
    if (!fixable.length) { void vscode.window.showInformationMessage('Saropa Scan: no safe fixes available.'); return; }
    const ok = await vscode.workspace.applyEdit(await buildWorkspaceEdit(root(), fixable));
    if (ok) { await vscode.workspace.saveAll(false); void scan(); }
  });
  reg('saropaScan.openHtmlReport', async () => {
    const p = reportPath(root());
    if (p) { await vscode.env.openExternal(vscode.Uri.file(p)); return; }
    void vscode.window.showInformationMessage('No HTML report found in .saropa_scan/. Run the CLI with --format html.');
  });
  reg('saropaScan.showRunLog', async () => {
    const p = path.join(logDir(root()), 'run.log');
    try { await vscode.window.showTextDocument(vscode.Uri.file(p)); } catch { output.show(); }
  });
  reg('saropaScan.refreshCatalog', async () => {
    const t = new Token();
    try { output.appendLine(await client.refreshCatalog(root(), t)); void vscode.window.showInformationMessage('Saropa catalog refreshed.'); }
    catch (e) { void vscode.window.showErrorMessage(`Catalog refresh failed: ${e instanceof Error ? e.message : String(e)}`); }
  });
  reg('saropaScan.revealFinding', async (f: Finding) => {
    const ed = await vscode.window.showTextDocument(fileUri(root(), f.file));
    const rg = toVsRange(findingToDiagnostic(f).range);
    ed.selection = new vscode.Selection(rg.start, rg.end); ed.revealRange(rg);
  });

  ctx.subscriptions.push(
    diags, output, status,
    vscode.window.registerTreeDataProvider('saropaScan.byRule', trees[0]),
    vscode.window.registerTreeDataProvider('saropaScan.clusters', trees[1]),
    vscode.window.registerTreeDataProvider('saropaScan.explorerRules', trees[2]),
    vscode.languages.registerCodeActionsProvider({ language: 'dart' },
      new ScanCodeActions(store, root, maxSafety), { providedCodeActionKinds: ScanCodeActions.kinds }),
    vscode.workspace.onDidSaveTextDocument((d) => {
      if (d.languageId !== 'dart' || !cfg().get<boolean>('scanOnSave', true)) return;
      debounced(vscode.workspace.asRelativePath(d.uri, false));
    }),
    { dispose: () => { debounced.cancel(); running?.cancel(); } },
  );
  status.text = '$(search) Saropa: idle';
  status.show();
}

export function deactivate(): void { /* disposables handle cleanup */ }
