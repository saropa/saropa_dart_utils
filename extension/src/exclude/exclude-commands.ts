/** Explorer / palette command: add files or folders to the exclude list. */
import * as vscode from 'vscode';
import { globForPath } from './exclude-glob';
import { ExcludeService } from './exclude-service';

async function isDirectory(uri: vscode.Uri): Promise<boolean> {
  try { return ((await vscode.workspace.fs.stat(uri)).type & vscode.FileType.Directory) !== 0; } catch { return false; }
}

/** Handler for `saropaScanner.excludeAdd`; accepts Explorer multi-selection, or prompts for a glob. */
export async function excludeAddCommand(svc: ExcludeService, uri?: vscode.Uri, all?: vscode.Uri[]): Promise<number> {
  const targets = all && all.length > 0 ? all : uri ? [uri] : [];
  const globs: string[] = [];
  for (const t of targets) {
    if (!vscode.workspace.getWorkspaceFolder(t)) { continue; }
    globs.push(globForPath(vscode.workspace.asRelativePath(t, false), await isDirectory(t)));
  }
  if (targets.length === 0) {
    const g = await vscode.window.showInputBox({ prompt: 'Glob to exclude from scanning (workspace-relative)', placeHolder: 'lib/generated/**' });
    if (g) { globs.push(g); }
  }
  let added = 0;
  for (const g of globs) {
    const r = await svc.add(g);
    if (r.ok) { added++; } else { void vscode.window.showWarningMessage(`Saropa Scanner: ${g}: ${r.error}`); }
    if (r.warning) { void vscode.window.showWarningMessage(`Saropa Scanner: ${r.warning}`); }
  }
  if (added > 0) { void vscode.window.showInformationMessage(`Saropa Scanner: excluded ${added} path(s).`); }
  return added;
}
