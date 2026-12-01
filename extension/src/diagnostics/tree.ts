/** The single findings tree: one view, grouped by rule, folder, kind or duplicate cluster. */
import * as vscode from 'vscode';
import { clusterKey, groupBy, isCluster } from '../core/mapping';
import { FindingStore } from '../core/store';
import { Finding } from '../core/types';
import { folderOf } from '../report/report-model';

export type GroupMode = 'rule' | 'folder' | 'kind' | 'cluster';
export const GROUP_MODES: readonly GroupMode[] = ['rule', 'folder', 'kind', 'cluster'];
export const DEFAULT_GROUP: GroupMode = 'rule';
export const isGroupMode = (v: unknown): v is GroupMode => GROUP_MODES.includes(v as GroupMode);

export interface GroupNode { t: 'group'; label: string; items: Finding[]; cluster: boolean }
export type Node = GroupNode | { t: 'finding'; f: Finding };

/** Pure: the top-level groups for a mode, largest first. Cluster mode lists only duplicate clusters. */
export function buildGroups(all: Finding[], mode: GroupMode): GroupNode[] {
  const cluster = mode === 'cluster';
  const pool = cluster ? all.filter(isCluster) : all;
  const key = (f: Finding): string => {
    switch (mode) {
      case 'rule': return f.ruleId;
      case 'folder': return folderOf(f.file);
      case 'kind': return f.kind;
      case 'cluster': return clusterKey(f);
    }
  };
  return [...groupBy(pool, key).entries()]
    .sort((a, b) => b[1].length - a[1].length || a[0].localeCompare(b[0]))
    .map(([k, items]) => ({ t: 'group' as const, items, cluster, label: cluster ? `Cluster ${k.slice(0, 8)}` : k }));
}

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
