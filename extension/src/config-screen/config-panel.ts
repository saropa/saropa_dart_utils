/** Config screen panel wiring (vscode side). FROZEN: not registered as a command or menu; kept for a later revival. */
import * as vscode from 'vscode';
import { getSettings, saveSettings } from '../core/vscode-settings';
import { ExcludeService } from '../exclude/exclude-service';
import { WorkspaceFiles } from '../scan/workspace-files';
import { ScreenDef, ScreenPanel } from '../webview/screen-panel';
import { buildConfigHtml } from './config-html';
import { ConfigOut, handleConfigMessage } from './config-messages';

export const CONFIG_VIEW_TYPE = 'saropaScanner.config';

export function openConfigPanel(ctx: vscode.ExtensionContext, excludes: ExcludeService, files: WorkspaceFiles): void {
  const def: ScreenDef = {
    viewType: CONFIG_VIEW_TYPE,
    title: 'Saropa Scanner: Settings',
    html: buildConfigHtml,
    onMessage: (m, post) => handleConfigMessage(m, {
      settings: getSettings, saveSettings, excludes, files: () => files.list(),
    }, post as (o: ConfigOut) => void),
  };
  ScreenPanel.createOrShow(def, ctx.extensionUri);
}

/** Ask an open Config screen to refresh (after an Explorer 'add to exclude'). */
export function refreshConfigPanel(): void { ScreenPanel.postTo(CONFIG_VIEW_TYPE, { type: 'notice', level: 'info', text: 'Exclude list changed. Reopen or save to refresh counts.' }); }
