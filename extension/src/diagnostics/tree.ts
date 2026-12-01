/** The single findings tree view (vscode side); grouping logic lives in group-by.ts. */
import * as vscode from 'vscode';
import { FindingStore } from '../core/store';
import { DEFAULT_GROUP, GroupMode, Node, buildGroups } from './group-by';

export class FindingsTree implements vscode.TreeDataProvider<Node> {
  private readonly emitter = new vscode.EventEmitter<Node | undefined>();
  readonly onDidChangeTreeData = this.emitter.event;
  constructor(private readonly store: FindingStore, private mode: GroupMode = DEFAULT_GROUP) {}

  get groupMode(): GroupMode { return this.mode; }
  setMode(mode: GroupMode): void { this.mode = mode; this.refresh(); }
  refresh(): void { this.emitter.fire(undefined); }

  getChildren(n?: Node): Node[] {
    if (!n) { return buildGroups(this.store.all(), this.mode); }
    return n.t === 'group' ? n.items.map((f) => ({ t: 'finding' as const, f })) : [];
  }

  getTreeItem(n: Node): vscode.TreeItem {
    if (n.t === 'group') {
      const it = new vscode.TreeItem(`${n.label} (${n.items.length})`, vscode.TreeItemCollapsibleState.Collapsed);
      it.description = n.cluster ? 'Extract to util' : undefined;
      it.tooltip = n.cluster ? n.items[0]?.message : undefined;
      it.iconPath = new vscode.ThemeIcon(n.cluster ? 'copy' : this.mode === 'folder' ? 'folder' : 'lightbulb');
      return it;
    }
    const f = n.f;
    const it = new vscode.TreeItem(`${f.file}:${f.range.startLine}`, vscode.TreeItemCollapsibleState.None);
    it.description = this.mode === 'rule' ? f.message : `${f.ruleId}: ${f.message}`;
    it.tooltip = f.snippet ? `${f.message}\n\n${f.snippet}` : f.message;
    it.command = { command: 'saropaScanner.revealFinding', title: 'Reveal', arguments: [f] };
    return it;
  }
}
