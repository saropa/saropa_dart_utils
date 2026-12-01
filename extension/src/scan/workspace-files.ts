/** Capped, cached Dart file listing (for exclude previews) invalidated by a debounced watcher. */
import * as vscode from 'vscode';
import { debounce } from '../core/cli';

export class WorkspaceFiles implements vscode.Disposable {
  private cache: { files: string[]; truncated: boolean } | undefined;
  private generation = 0;
  private readonly watcher = vscode.workspace.createFileSystemWatcher('**/*.dart');
  private readonly invalidate = debounce(() => { this.generation++; this.cache = undefined; }, 1000);

  constructor(private readonly maxFiles: () => number) {
    this.watcher.onDidCreate(this.invalidate);
    this.watcher.onDidDelete(this.invalidate);
  }

  /** Workspace-relative `.dart` paths, hard-capped. Cache is written only if not invalidated mid-await. */
  async list(): Promise<{ files: string[]; truncated: boolean }> {
    if (this.cache) { return this.cache; }
    const gen = this.generation;
    const cap = this.maxFiles();
    const uris = await vscode.workspace.findFiles('**/*.dart', '**/{.dart_tool,build,node_modules,.git}/**', cap + 1);
    const result = { files: uris.slice(0, cap).map((u) => vscode.workspace.asRelativePath(u, false)), truncated: uris.length > cap };
    if (gen === this.generation) { this.cache = result; }
    return result;
  }

  dispose(): void { this.invalidate.cancel(); this.watcher.dispose(); }
}
