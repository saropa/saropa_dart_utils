/** Generic singleton editor-tab webview panel: wires CSP/nonce HTML and the typed `{type}` message channel. */
import * as vscode from 'vscode';
import { getNonce } from './webview-csp';

export interface ScreenDef {
  viewType: string;
  title: string;
  html(nonce: string, cspSource: string): string;
  /** Called for every message from the webview; `post` sends `{type}` messages back. Must not throw. */
  onMessage(msg: unknown, post: (m: object) => void): Promise<void>;
  onDispose?(): void;
}

export class ScreenPanel {
  private static open = new Map<string, ScreenPanel>();
  private readonly disposables: vscode.Disposable[] = [];

  static createOrShow(def: ScreenDef, extensionUri: vscode.Uri): ScreenPanel {
    const existing = ScreenPanel.open.get(def.viewType);
    if (existing) { existing.panel.reveal(); return existing; }
    const panel = vscode.window.createWebviewPanel(def.viewType, def.title, vscode.ViewColumn.Active,
      { enableScripts: true, retainContextWhenHidden: true, localResourceRoots: [vscode.Uri.joinPath(extensionUri, 'media')] });
    const sp = new ScreenPanel(panel, def);
    ScreenPanel.open.set(def.viewType, sp);
    return sp;
  }

  static disposeAll(): void {
    for (const p of [...ScreenPanel.open.values()]) { p.panel.dispose(); }
  }

  static postTo(viewType: string, m: object): void {
    void ScreenPanel.open.get(viewType)?.panel.webview.postMessage(m);
  }

  private constructor(private readonly panel: vscode.WebviewPanel, private readonly def: ScreenDef) {
    panel.webview.html = def.html(getNonce(), panel.webview.cspSource);
    const post = (m: object): void => { void panel.webview.postMessage(m); };
    this.disposables.push(
      panel.webview.onDidReceiveMessage((m: unknown) => { void def.onMessage(m, post).catch((e: unknown) => {
        post({ type: 'error', message: e instanceof Error ? e.message : String(e) });
      }); }),
      panel.onDidDispose(() => this.dispose()),
    );
  }

  private dispose(): void {
    ScreenPanel.open.delete(this.def.viewType);
    this.def.onDispose?.();
    this.disposables.forEach((d) => d.dispose());
    this.panel.dispose();
  }
}
