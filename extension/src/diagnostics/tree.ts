/** Tree views: findings by rule and duplicate clusters. */
import * as vscode from 'vscode';
import { clusterKey, groupBy, isCluster } from '../core/mapping';
import { FindingStore } from '../core/store';
import { Finding } from '../core/types';

type Node =
  | { t: 'group'; label: string; items: Finding[]; cluster: boolean }
  | { t: 'finding'; f: Finding };

export class FindingsTree implements vscode.TreeDataProvider<Node> {
  private readonly emitter = new vscode.EventEmitter<Node | undefined>();
  readonly onDidChangeTreeData = this.emitter.event;
  constructor(private readonly store: FindingStore, private readonly mode: 'rule' | 'cluster') {}
  refresh(): void { this.emitter.fire(undefined); }

  getChildren(n?: Node): Node[] {
    if (!n) {
      const all = this.store.all().filter((f) => (this.mode === 'cluster' ? isCluster(f) : !isCluster(f)));
      const groups = groupBy(all, (f) => (this.mode === 'cluster' ? clusterKey(f) : f.ruleId));
      return [...groups.entries()].sort((a, b) => b[1].length - a[1].length).map(([k, items]) => ({
        t: 'group' as const, items, cluster: this.mode === 'cluster',
        label: this.mode === 'cluster' ? `Cluster ${k.slice(0, 8)}` : k,
      }));
    }
    return n.t === 'group' ? n.items.map((f) => ({ t: 'finding' as const, f })) : [];
  }

  getTreeItem(n: Node): vscode.TreeItem {
    if (n.t === 'group') {
      const it = new vscode.TreeItem(`${n.label} (${n.items.length})`, vscode.TreeItemCollapsibleState.Collapsed);
      if (n.cluster) {
        it.description = 'Extract to util';
        it.tooltip = n.items[0]?.message;
        it.iconPath = new vscode.ThemeIcon('copy');
      } else {
        it.iconPath = new vscode.ThemeIcon('lightbulb');
      }
      return it;
    }
    const f = n.f;
    const it = new vscode.TreeItem(`${f.file}:${f.range.startLine}`, vscode.TreeItemCollapsibleState.None);
    it.description = f.message;
    it.tooltip = f.snippet ? `${f.message}\n\n${f.snippet}` : f.message;
    it.command = { command: 'saropaScanner.revealFinding', title: 'Reveal', arguments: [f] };
    return it;
  }
}
