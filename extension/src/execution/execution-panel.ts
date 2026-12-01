/** Execution screen panel wiring (vscode side): streams ScanService state to the webview. */
import * as vscode from 'vscode';
import { ScannerClient } from '../core/types';
import { getSettings, workspaceRoot } from '../core/vscode-settings';
import { ScanService } from '../scan/scan-service';
import { throttle } from '../scan/safeguards';
import { ScreenDef, ScreenPanel } from '../webview/screen-panel';
import { buildExecutionHtml } from './execution-html';
import { ExecutionOut, executionState, handleExecutionMessage } from './execution-messages';

export const EXECUTION_VIEW_TYPE = 'saropaScanner.execution';

export function openExecutionPanel(ctx: vscode.ExtensionContext, service: ScanService, findingCount: () => number, client: ScannerClient): void {
  const deps = {
    progress: () => service.progress, findings: findingCount, safety: () => getSettings().safetyLevel, trusted: () => vscode.workspace.isTrusted,
    command: () => client.previewCommand?.(workspaceRoot(), 'scan') ?? '',
    start: (a: 'scan' | 'fix' | 'dupes') => { void service.run(a); }, cancel: () => service.cancel(),
  };
  let unsub: (() => void) | undefined;
  const def: ScreenDef = {
    viewType: EXECUTION_VIEW_TYPE,
    title: 'Saropa Scanner: Run',
    html: buildExecutionHtml,
    onMessage: async (m, post) => {
      if (!unsub) {
        const push = throttle(() => post(executionState(deps)), 100);
        unsub = service.onDidChange(() => push());
      }
      handleExecutionMessage(m, deps, post as (o: ExecutionOut) => void);
    },
    onDispose: () => { unsub?.(); unsub = undefined; },
  };
  ScreenPanel.createOrShow(def, ctx.extensionUri);
}
