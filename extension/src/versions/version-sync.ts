/** Keeps the current UtilsVersionInfo: pubspec/lock scan + `doctor --json` catalog target + opt-in cached pub.dev latest. */
import * as vscode from 'vscode';
import { Token } from '../core/cancel-token';
import { parseDoctorVersions } from '../core/doctor';
import { getSetting } from '../core/vscode-settings';
import { ScannerClient } from '../core/types';
import { LatestCache, cacheFresh, fetchLatest } from './pub-latest';
import { UtilsVersionInfo, emptyVersionInfo, oldestResolved } from './version-info';
import { scanWorkspaceFolder } from './workspace-scan';

const LATEST_KEY = 'saropaUtils.versionCheck.latest';

export class VersionSync implements vscode.Disposable {
  private last: UtilsVersionInfo = emptyVersionInfo();
  private inflight: Promise<UtilsVersionInfo> | undefined;
  private readonly emitter = new vscode.EventEmitter<UtilsVersionInfo>();
  readonly onDidChange = this.emitter.event;
  private readonly watcher: vscode.FileSystemWatcher[];
  private timer: ReturnType<typeof setTimeout> | undefined;

  constructor(private readonly ctx: vscode.ExtensionContext, private readonly client: ScannerClient, private readonly log: (l: string) => void,
    private readonly onCliVersion?: (v: string | undefined) => void) {
    const reload = (): void => { if (this.timer) { clearTimeout(this.timer); } this.timer = setTimeout(() => { void this.refresh(); }, 1500); };
    this.watcher = ['**/pubspec.yaml', '**/pubspec.lock'].map((g) => {
      const w = vscode.workspace.createFileSystemWatcher(g);
      w.onDidChange(reload); w.onDidCreate(reload); w.onDidDelete(reload);
      return w;
    });
  }

  get current(): UtilsVersionInfo { return this.last; }

  /** Re-read pubspecs and doctor; coalesces concurrent calls. Never throws. */
  refresh(): Promise<UtilsVersionInfo> {
    this.inflight ??= this.load().catch((e: unknown) => { this.log(`version sync failed: ${e instanceof Error ? e.message : String(e)}`); return this.last; })
      .finally(() => { this.inflight = undefined; });
    return this.inflight;
  }

  private async load(): Promise<UtilsVersionInfo> {
    const folders = vscode.workspace.workspaceFolders ?? [];
    const projects = [];
    for (const f of folders) {
      const rows = await scanWorkspaceFolder(f.uri.fsPath);
      // Multi-root: prefix the folder name so rows stay distinguishable.
      projects.push(...(folders.length > 1 ? rows.map((r) => ({ ...r, pubspec: `${f.name}/${r.pubspec}` })) : rows));
    }
    let catalogTarget: string | undefined;
    // doctor spawns the scanner, so it is trust-gated; untrusted workspaces still get the pubspec facts.
    if (vscode.workspace.isTrusted && folders.length > 0) {
      try {
        const dv = parseDoctorVersions(await this.client.doctor(folders[0].uri.fsPath, new Token()));
        catalogTarget = dv.catalogTarget; this.onCliVersion?.(dv.scanner);
      }
      catch { /* scanner not configured yet: the version line just says the catalog version is unknown */ }
    }
    const info: UtilsVersionInfo = { projects, catalogTarget, latest: this.cachedLatest(), installedVersion: oldestResolved(projects.filter((p) => p.installed)) };
    this.last = info;
    this.emitter.fire(info);
    void this.maybeFetchLatest();
    return info;
  }

  private cachedLatest(): string | undefined {
    return getSetting<boolean>('versionCheck.pubDev', false) ? this.ctx.globalState.get<LatestCache>(LATEST_KEY)?.version : undefined;
  }

  /** Opt-in only; fire-and-forget; a failed lookup is cached as such for a day. */
  private async maybeFetchLatest(): Promise<void> {
    if (!getSetting<boolean>('versionCheck.pubDev', false)) { return; }
    if (cacheFresh(this.ctx.globalState.get<LatestCache>(LATEST_KEY), Date.now())) { return; }
    const version = await fetchLatest();
    await this.ctx.globalState.update(LATEST_KEY, { version, at: Date.now() } satisfies LatestCache);
    if (version && version !== this.last.latest) { this.last = { ...this.last, latest: version }; this.emitter.fire(this.last); }
  }

  dispose(): void {
    if (this.timer) { clearTimeout(this.timer); }
    this.watcher.forEach((w) => w.dispose());
    this.emitter.dispose();
  }
}
