/** Activation: builds services, registers commands/providers/views. Kept separate so extension.ts stays thin. */
import * as os from 'os';
import * as path from 'path';
import * as vscode from 'vscode';
import { GROUP_KEY, registerCommands } from './commands';
import { VIEW_ID } from './core/ids';
import { CliScannerClient } from './core/scanner-client';
import { FindingStore } from './core/store';
import { ScannerClient } from './core/types';
import { SETTINGS_PREFIX } from './core/settings';
import { getExcludes, getSettings, saveExcludes, workspaceRoot } from './core/vscode-settings';
import { debounce } from './core/cli';
import { UNTRUSTED_MESSAGE } from './core/trust';
import { appendRunLog, writeLastRun } from './core/run-log';
import { ScanCodeActions } from './diagnostics/actions';
import { publishDiagnostics } from './diagnostics/publish';
import { isGroupMode } from './diagnostics/group-by';
import { FindingsTree } from './diagnostics/tree';
import { ExcludeService } from './exclude/exclude-service';
import { ProgressReporter } from './progress/progress-reporter';
import { createScannerApi } from './api/scanner-api';
import { ScannerApi } from './api/api-types';
import { ScanService } from './scan/scan-service';
import { underMemoryPressure } from './scan/safeguards';
import { ScreenPanel } from './webview/screen-panel';

const MANAGE_TRUST = 'Manage Workspace Trust';

/** Explain why scanning is off and offer the built-in trust editor. */
function promptTrust(): void {
  void vscode.window.showWarningMessage(UNTRUSTED_MESSAGE, MANAGE_TRUST)
    .then((c) => { if (c === MANAGE_TRUST) { void vscode.commands.executeCommand('workbench.trust.manage'); } });
}

export function runActivation(ctx: vscode.ExtensionContext, output: vscode.OutputChannel, clientOverride?: ScannerClient): ScannerApi {
  const cfg = (): vscode.WorkspaceConfiguration => vscode.workspace.getConfiguration(SETTINGS_PREFIX);
  const client: ScannerClient = clientOverride ?? new CliScannerClient(() => ({
    command: cfg().get<string>('command', 'dart run saropa_scan:saropa_scan'), scannerPath: cfg().get<string>('scannerPath', ''),
    isTrusted: () => vscode.workspace.isTrusted,
  }));
  const store = new FindingStore();
  const log = (l: string): void => { output.appendLine(l); appendRunLog(workspaceRoot(), l); };
  const service = new ScanService({ client, store, root: workspaceRoot, settings: getSettings, excludes: getExcludes, log, isTrusted: () => vscode.workspace.isTrusted });
  const excludes = new ExcludeService({ get: getExcludes, set: saveExcludes, client, root: workspaceRoot });
  const diags = vscode.languages.createDiagnosticCollection('saropa_scan');
  const savedMode = ctx.workspaceState.get<string>(GROUP_KEY);
  const tree = new FindingsTree(store, isGroupMode(savedMode) ? savedMode : undefined);
  const listeners = new Set<() => void>();
  const apiChanged = new vscode.EventEmitter<void>();
  const reporter = new ProgressReporter(service, () => store.count());

  const publish = (): void => {
    const withheld = publishDiagnostics(diags, store, workspaceRoot(), getSettings().maxFindings);
    if (withheld > 0) { log(`${withheld} finding(s) not shown in Problems (saropaScanner.maxFindings); see the Report screen.`); }
    tree.refresh();
    reporter.idle();
    listeners.forEach((l) => l());
    apiChanged.fire();
  };
  let lastAction: string | undefined;
  service.onDidChange((s) => {
    if (s.running) { lastAction = s.action; return; }
    if (s.error === UNTRUSTED_MESSAGE) { promptTrust(); return; }
    if (s.error) { void vscode.window.showErrorMessage(`Saropa Scanner failed: ${s.error}`, 'Show Log').then((c) => { if (c) { output.show(); } }); return; }
    if (s.cancelled) { return; }
    if (lastAction === 'fix') { lastAction = undefined; void service.run('scan'); return; }
    if (lastAction && lastAction !== 'fix') { writeLastRun(workspaceRoot(), store.all()); }
    lastAction = undefined;
    publish();
  });

  const saveScan = debounce((f: string) => {
    // Never preempt a workspace-wide run, and back off when the machine is short of memory.
    if (!vscode.workspace.isTrusted || service.workspaceBusy || underMemoryPressure(os.freemem(), getSettings().minFreeMemoryMb)) { return; }
    void service.run('scan', f);
  }, getSettings().scanOnSaveDebounceMs);

  void vscode.workspace.findFiles('**/pubspec.yaml', '**/node_modules/**', 1)
    .then((r) => vscode.commands.executeCommand('setContext', 'saropaScanner.isDartProject', r.length > 0));

  registerCommands({ ctx, service, store, excludes, client, output, tree, root: workspaceRoot,
    onChange: (cb) => { listeners.add(cb); return () => listeners.delete(cb); }, publish });

  // Trust can be granted mid-session: tell the user scanning is now available (nothing runs automatically).
  if (!vscode.workspace.isTrusted) { log('Workspace is not trusted: scanning is disabled until trust is granted.'); }
  void vscode.commands.executeCommand('setContext', 'saropaScanner.trusted', vscode.workspace.isTrusted);

  ctx.subscriptions.push(
    vscode.workspace.onDidGrantWorkspaceTrust(() => {
      void vscode.commands.executeCommand('setContext', 'saropaScanner.trusted', true);
      log('Workspace trust granted: scanning is enabled.');
      void vscode.window.showInformationMessage('Saropa Scanner: workspace trusted, scanning is now enabled.');
    }),
    diags, reporter, apiChanged,
    vscode.window.registerTreeDataProvider(VIEW_ID, tree),
    vscode.languages.registerCodeActionsProvider({ language: 'dart' },
      new ScanCodeActions(store, workspaceRoot, () => getSettings().safetyLevel), { providedCodeActionKinds: ScanCodeActions.kinds }),
    vscode.workspace.onDidSaveTextDocument((d) => {
      if (d.languageId === 'dart' && getSettings().scanOnSave && path.isAbsolute(d.uri.fsPath)) {
        saveScan(vscode.workspace.asRelativePath(d.uri, false));
      }
    }),
    { dispose: () => { saveScan.cancel(); service.cancel(); } },
  );
  return createScannerApi({ store, service, version: String(ctx.extension.packageJSON?.version ?? ''), onDidChange: apiChanged.event });
}

export function disposeActivation(): void { ScreenPanel.disposeAll(); }
