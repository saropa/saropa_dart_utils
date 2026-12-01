/** vscode-backed settings access (the only place touching WorkspaceConfiguration for scanner settings). */
import * as vscode from 'vscode';
import { DEFAULT_EXCLUDE, KEYS, ScannerSettings, SETTINGS_PREFIX, readSettings } from './settings';

const section = (): vscode.WorkspaceConfiguration => vscode.workspace.getConfiguration(SETTINGS_PREFIX);

export const getSettings = (): ScannerSettings => readSettings((k, d) => section().get(k, d));
export const getExcludes = (): string[] => section().get<string[]>('exclude', DEFAULT_EXCLUDE);
export const workspaceRoot = (): string => vscode.workspace.workspaceFolders?.[0]?.uri.fsPath ?? '';

export async function saveSettings(s: ScannerSettings): Promise<void> {
  const target = vscode.workspace.workspaceFolders ? vscode.ConfigurationTarget.Workspace : vscode.ConfigurationTarget.Global;
  for (const [field, key] of Object.entries(KEYS)) {
    await section().update(key, (s as unknown as Record<string, unknown>)[field], target);
  }
}

export async function saveExcludes(globs: string[]): Promise<void> {
  const target = vscode.workspace.workspaceFolders ? vscode.ConfigurationTarget.Workspace : vscode.ConfigurationTarget.Global;
  await section().update('exclude', globs, target);
}
