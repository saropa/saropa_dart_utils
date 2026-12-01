/** Runs `pub add` / `pub upgrade` for saropa_dart_utils: explicit confirmation with the exact command, then a visible task terminal. */
import * as path from 'path';
import * as vscode from 'vscode';
import { PubCommand, buildAddCommand, buildUpgradeCommand, formatCommand } from './pub-command';
import { ProjectUtilsInfo } from './version-info';
import { UTILS_PACKAGE } from './pubspec-parse';

const RUN = 'Run';

/** Absolute directory of a project row (rows are workspace-relative; multi-root rows carry a folder-name prefix). */
export function projectDir(p: ProjectUtilsInfo): string | undefined {
  const folders = vscode.workspace.workspaceFolders ?? [];
  const multi = folders.length > 1;
  const folder = multi ? folders.find((f) => p.pubspec.startsWith(`${f.name}/`)) : folders[0];
  if (!folder) { return undefined; }
  const rel = multi ? p.pubspec.slice(folder.name.length + 1) : p.pubspec;
  return path.dirname(path.join(folder.uri.fsPath, rel));
}

export async function pickProject(targets: readonly ProjectUtilsInfo[], title: string): Promise<ProjectUtilsInfo | undefined> {
  if (targets.length <= 1) { return targets[0]; }
  const hit = await vscode.window.showQuickPick(targets.map((t) => ({ label: t.name ?? t.pubspec, description: t.pubspec, t })), { title });
  return hit?.t;
}

/** Shows the exact command and folder in a modal; runs only on "Run". Resolves the exit code (undefined when declined or unknown). */
export async function confirmAndRun(cmd: PubCommand, dir: string): Promise<number | undefined> {
  if (!vscode.workspace.isTrusted) { void vscode.window.showWarningMessage('Saropa Utils: trust this workspace before running pub commands.'); return undefined; }
  const choice = await vscode.window.showInformationMessage(`Saropa Utils will run:\n\n${formatCommand(cmd)}\n\nin ${dir}`, { modal: true }, RUN);
  if (choice !== RUN) { return undefined; }
  const task = new vscode.Task({ type: 'saropaUtils.pub' }, vscode.TaskScope.Workspace, formatCommand(cmd), 'Saropa Utils',
    new vscode.ShellExecution(cmd.executable, cmd.args, { cwd: dir }));
  task.presentationOptions = { reveal: vscode.TaskRevealKind.Always, focus: false, clear: false };
  const exec = await vscode.tasks.executeTask(task);
  return new Promise((resolve) => {
    const sub = vscode.tasks.onDidEndTaskProcess((e) => {
      if (e.execution === exec) { sub.dispose(); resolve(e.exitCode ?? -1); }
    });
  });
}

export async function addPackage(targets: readonly ProjectUtilsInfo[]): Promise<boolean> {
  const p = await pickProject(targets, `Add ${UTILS_PACKAGE} to which package?`);
  const dir = p && projectDir(p);
  if (!p || !dir) { return false; }
  return (await confirmAndRun(buildAddCommand(p.hasFlutter), dir)) === 0;
}

export async function upgradePackage(targets: readonly ProjectUtilsInfo[], to?: string): Promise<boolean> {
  const p = await pickProject(targets, `Upgrade ${UTILS_PACKAGE} in which package?`);
  const dir = p && projectDir(p);
  if (!p || !dir) { return false; }
  const dep = p.constraint !== undefined ? { section: 'dependencies' as const, source: 'hosted' as const, constraint: p.constraint } : undefined;
  return (await confirmAndRun(buildUpgradeCommand(p.hasFlutter, dep, to), dir)) === 0;
}
