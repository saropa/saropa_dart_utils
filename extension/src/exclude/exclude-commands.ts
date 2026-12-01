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

/** Handler for `saropaScanner.excludeList`: pick entries of the exclude list to remove. */
export async function excludeEditCommand(svc: ExcludeService): Promise<number> {
  const current = svc.list();
  if (current.length === 0) { void vscode.window.showInformationMessage('Saropa Scanner: the exclude list is empty.'); return 0; }
  const picked = await vscode.window.showQuickPick(current.map((g) => ({ label: g })),
    { canPickMany: true, title: 'Saropa Scanner: exclude list', placeHolder: 'Tick entries to remove from the exclude list' });
  let removed = 0;
  for (const p of picked ?? []) {
    const r = await svc.remove(p.label);
    if (r.ok) { removed++; } else { void vscode.window.showWarningMessage(`Saropa Scanner: ${p.label}: ${r.error}`); }
    if (r.warning) { void vscode.window.showWarningMessage(`Saropa Scanner: ${r.warning}`); }
  }
  if (removed > 0) { void vscode.window.showInformationMessage(`Saropa Scanner: removed ${removed} exclude entr${removed === 1 ? 'y' : 'ies'}.`); }
  return removed;
}
