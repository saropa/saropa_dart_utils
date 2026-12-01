/** vscode-backed settings access (the only place touching WorkspaceConfiguration for scanner settings). */
import * as vscode from 'vscode';
import { readWithLegacy, userLevelOnly } from './legacy-settings';
import { DEFAULT_EXCLUDE, KEYS, LEGACY_SETTINGS_PREFIX, MACHINE_ONLY_KEYS, ScannerSettings, SETTINGS_PREFIX, readSettings } from './settings';

const section = (): vscode.WorkspaceConfiguration => vscode.workspace.getConfiguration(SETTINGS_PREFIX);

const legacy = (): vscode.WorkspaceConfiguration => vscode.workspace.getConfiguration(LEGACY_SETTINGS_PREFIX);

/** Read `saropaUtils.<key>`; when the user never set it, fall back to a value under the old `saropaScanner.<key>`. */
export function getSetting<T>(key: string, d: T): T {
  const [cur, old] = [section().inspect<T>(key), legacy().inspect<T>(key)];
  if (MACHINE_ONLY_KEYS.includes(key)) { return readWithLegacy<T>(userLevelOnly(cur), userLevelOnly(old), cur?.defaultValue ?? d); }
  return readWithLegacy<T>(cur, old, section().get<T>(key, d));
}

export const getSettings = (): ScannerSettings => readSettings((k, d) => getSetting(k, d));
export const getExcludes = (): string[] => getSetting<string[]>('exclude', DEFAULT_EXCLUDE);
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
