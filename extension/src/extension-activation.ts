/** Activation: builds services, registers commands/providers/views. Kept separate so extension.ts stays thin. */
import * as os from 'os';
import { CpuSampler, effectiveLoad } from './cli/cpu-sampler';
import * as path from 'path';
import * as vscode from 'vscode';
import { GROUP_KEY, registerCommands } from './commands';
import { DEFAULT_SCAN_COMMAND, VIEW_ID } from './core/ids';
import { CliScannerClient } from './core/scanner-client';
import { FindingStore } from './core/store';
import { ScannerClient } from './core/types';
import { getExcludes, getSetting, getSettings, saveExcludes, workspaceRoot } from './core/vscode-settings';
import { debounce } from './core/cli';
import { UNTRUSTED_MESSAGE } from './core/trust';
import { promptTrust } from './core/trust-prompt';
import { appendRunLog, writeLastRun } from './core/run-log';
import { ScanCodeActions } from './diagnostics/actions';
import { publishDiagnostics } from './diagnostics/publish';
import { isGroupMode } from './diagnostics/group-by';
import { FindingsTree } from './diagnostics/tree';
import { ExcludeService } from './exclude/exclude-service';
import { ProgressReporter } from './progress/progress-reporter';
import { createScannerApi } from './api/scanner-api';
import { CliManager } from './cli/cli-manager';
import { registerCopyDiagnostics } from './cli/copy-diagnostics';
import { startSelfCheck } from './cli/self-check-startup';
import { machineBusy } from './cli/policy';
import { SaveScanGate } from './scan/save-gate';
import { maybeShowNudge } from './versions/nudge';
import { VersionSync } from './versions/version-sync';
import { formatVersionLine } from './versions/version-info';
import { clusterKey, isCluster } from './core/mapping';
import { ScannerApi } from './api/api-types';
import { ScanService } from './scan/scan-service';
import { ScreenPanel } from './webview/screen-panel';

export function runActivation(ctx: vscode.ExtensionContext, output: vscode.OutputChannel, clientOverride?: ScannerClient): ScannerApi {
  const log = (l: string): void => { output.appendLine(l); appendRunLog(workspaceRoot(), l); };
  // output.show: the scanner build-failure notification offers "Show Log" so the full Dart output is one click away.
  const cli = new CliManager(ctx, log, () => output.show());
  const client: ScannerClient = clientOverride ?? new CliScannerClient(() => ({
    // The shared default keeps scans, discovery and the setup check on one command.
    command: getSetting<string>('command', DEFAULT_SCAN_COMMAND), scannerPath: getSetting<string>('scannerPath', ''),
    isTrusted: () => vscode.workspace.isTrusted, resolve: () => cli.resolve(),
    polite: () => getSettings().politeMode, jobs: () => getSettings().jobs,
  }));
  const versions = new VersionSync(ctx, client, log, (v) => cli.noteVersion(v));
  const store = new FindingStore();
  const wsKey = (): string => workspaceRoot();
  const opportunities = (): number => store.all().filter((f) => !isCluster(f)).length;
  const counts = (): { utils: number; repeated: number } => ({ utils: opportunities(), repeated: new Set(store.all().filter(isCluster).map(clusterKey)).size });
  const installed = (): string | undefined => versions.current.installedVersion;
  const service = new ScanService({ client, store, root: workspaceRoot, settings: getSettings, excludes: getExcludes, log, isTrusted: () => vscode.workspace.isTrusted });
  const excludes = new ExcludeService({ get: getExcludes, set: saveExcludes, client, root: workspaceRoot });
  const diags = vscode.languages.createDiagnosticCollection('saropa_scan');
  const savedMode = ctx.workspaceState.get<string>(GROUP_KEY);
  const tree = new FindingsTree(store, isGroupMode(savedMode) ? savedMode : undefined, installed);
  const listeners = new Set<() => void>();
  const apiChanged = new vscode.EventEmitter<void>();
  let cliLine = '';
  const reporter = new ProgressReporter(service, counts, () => `${formatVersionLine(versions.current)}\n${cliLine}`);
  void cli.describe().then((d) => { cliLine = d; reporter.idle(); }).catch(() => undefined);

  const publish = (): void => {
    const withheld = publishDiagnostics(diags, store, workspaceRoot(), { maxFindings: getSettings().maxFindings, installed });
    if (withheld > 0) { log(`${withheld} finding(s) not shown in Problems (saropaUtils.maxFindings); see the Report screen.`); }
    tree.refresh();
    reporter.idle();
    listeners.forEach((l) => l());
    apiChanged.fire();
    void versions.refresh().then(() => maybeShowNudge(ctx, versions, opportunities(), wsKey())).catch(() => undefined);
  };
  let lastAction: string | undefined;
  service.onDidChange((s) => {
    if (s.running) { lastAction = s.action; return; }
    if (s.error === UNTRUSTED_MESSAGE) { promptTrust(); return; }
    if (s.error) { void vscode.window.showErrorMessage(`Saropa Utils failed: ${s.error}`, 'Show Log').then((c) => { if (c) { output.show(); } }); return; }
    if (s.cancelled) { return; }
    if (lastAction === 'fix') { lastAction = undefined; void service.run('scan', undefined, { queue: true }); return; }
    if (lastAction && lastAction !== 'fix') { writeLastRun(workspaceRoot(), store.all()); }
    lastAction = undefined;
    publish();
  });

  // Save-triggered scans run only the fast utils scan (catalog + library match) for the saved file. Repeated-code analysis is
  // whole-project, so it is skipped for cost (not importance) unless `scanOnSave.includeRepeatedCode` is on. They yield to a busy machine.
  const lintsActive = (): boolean => vscode.extensions.getExtension('saropa.saropa-lints')?.isActive === true;
  const cpu = new CpuSampler({ cpus: () => os.cpus(), now: () => Date.now(), setTimer: (fn, ms) => { const t = setTimeout(fn, ms); t.unref?.(); return t; } });
  const gate = new SaveScanGate({
    verdict: () => machineBusy({ load1: effectiveLoad(process.platform, os.loadavg()[0], os.cpus().length, cpu), cores: os.cpus().length, freeBytes: os.freemem(), minFreeMb: getSettings().minFreeMemoryMb,
      lintsActive: lintsActive(), polite: getSettings().politeMode }),
    run: async (f) => {
      if (service.workspaceBusy) { return; }
      await service.run('scan', f);
      if (getSettings().scanOnSaveIncludeRepeated && !service.workspaceBusy) { await service.run('dupes'); }
    },
    hint: (t) => reporter.hint(t), setTimer: (fn, ms) => setTimeout(fn, ms), clearTimer: (t) => clearTimeout(t as ReturnType<typeof setTimeout>),
  });
  const saveScan = debounce((f: string) => { if (vscode.workspace.isTrusted && !service.workspaceBusy) { gate.request(f); } }, getSettings().scanOnSaveDebounceMs);

  void vscode.workspace.findFiles('**/pubspec.yaml', '**/node_modules/**', 1)
    .then((r) => vscode.commands.executeCommand('setContext', 'saropaUtils.isDartProject', r.length > 0));

  registerCommands({ ctx, service, store, excludes, client, output, tree, root: workspaceRoot, versions, cli, opportunities,
    onChange: (cb) => { listeners.add(cb); return () => listeners.delete(cb); }, publish });

  // Trust can be granted mid-session: tell the user scanning is now available (nothing runs automatically).
  if (!vscode.workspace.isTrusted) { log('Workspace is not trusted: scanning is disabled until trust is granted.'); }
  void vscode.commands.executeCommand('setContext', 'saropaUtils.trusted', vscode.workspace.isTrusted);

  ctx.subscriptions.push(
    vscode.workspace.onDidGrantWorkspaceTrust(() => {
      void vscode.commands.executeCommand('setContext', 'saropaUtils.trusted', true);
      log('Workspace trust granted: scanning is enabled.');
      void vscode.window.showInformationMessage('Saropa Utils: workspace trusted, scanning is now enabled.');
    }),
    diags, reporter, apiChanged, versions, { dispose: () => { gate.dispose(); (client as { dispose?: () => void }).dispose?.(); } },
    vscode.workspace.onDidChangeConfiguration((e) => { if (e.affectsConfiguration('saropaUtils.cli') || e.affectsConfiguration('saropaUtils.command') || e.affectsConfiguration('saropaScanner')) { cli.reset(); void cli.describe().then((d) => { cliLine = d; reporter.idle(); }); } }),
    vscode.window.registerTreeDataProvider(VIEW_ID, tree),
    vscode.languages.registerCodeActionsProvider({ language: 'dart' },
      new ScanCodeActions(store, workspaceRoot, () => getSettings().safetyLevel, installed), { providedCodeActionKinds: ScanCodeActions.kinds }),
    vscode.workspace.onDidSaveTextDocument((d) => {
      if (d.languageId === 'dart' && getSettings().scanOnSave && path.isAbsolute(d.uri.fsPath)) {
        saveScan(vscode.workspace.asRelativePath(d.uri, false));
      }
    }),
    { dispose: () => { saveScan.cancel(); service.cancel(); } },
  );
  void versions.refresh().then(() => maybeShowNudge(ctx, versions, opportunities(), wsKey())).catch(() => undefined);
  // The button on every scanner warning runs this command; warnings only appear after activation has returned.
  ctx.subscriptions.push(registerCopyDiagnostics({ ctx, cli, client, root: workspaceRoot }));
  // After cli.describe() above: the check waits on that discovery rather than starting (and prompting from) its own.
  ctx.subscriptions.push(startSelfCheck({ ctx, cli, client, root: workspaceRoot, log }));
  return createScannerApi({ store, service, version: String(ctx.extension.packageJSON?.version ?? ''), onDidChange: apiChanged.event,
    versionInfo: () => versions.refresh(), root: workspaceRoot });
}

export function disposeActivation(): void { ScreenPanel.disposeAll(); }
