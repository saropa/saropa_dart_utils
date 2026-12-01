/** The single findings tree view (vscode side); grouping logic lives in group-by.ts. Two peer sections: utils opportunities, repeated code. */
import * as vscode from 'vscode';
import { FindingStore } from '../core/store';
import { upgradeNote } from '../versions/needs-upgrade';
import { DEFAULT_GROUP, GroupMode, Node, buildSections, placesLabel, utilMember } from './group-by';

export class FindingsTree implements vscode.TreeDataProvider<Node> {
  private readonly emitter = new vscode.EventEmitter<Node | undefined>();
  readonly onDidChangeTreeData = this.emitter.event;
  constructor(private readonly store: FindingStore, private mode: GroupMode = DEFAULT_GROUP, private readonly installed: () => string | undefined = () => undefined) {}

  get groupMode(): GroupMode { return this.mode; }
  setMode(mode: GroupMode): void { this.mode = mode; this.refresh(); }
  refresh(): void { this.emitter.fire(undefined); }

  getChildren(n?: Node): Node[] {
    if (!n) { return buildSections(this.store.all(), this.mode); }
    if (n.t === 'section') { return n.groups; }
    return n.t === 'group' ? n.items.map((f) => ({ t: 'finding' as const, f })) : [];
  }

  getTreeItem(n: Node): vscode.TreeItem {
    if (n.t === 'section') {
      const it = new vscode.TreeItem(n.id === 'utils' ? `${n.label} (${n.count})` : `${n.label} (${n.count} cluster${n.count === 1 ? '' : 's'})`, vscode.TreeItemCollapsibleState.Expanded);
      it.iconPath = new vscode.ThemeIcon(n.id === 'utils' ? 'lightbulb' : 'copy');
      it.contextValue = `section.${n.id}`;
      return it;
    }
    if (n.t === 'group') {
      const label = this.mode === 'util' && !n.cluster ? `${n.label} - ${placesLabel(n.items.length)}` : `${n.label} (${n.items.length})`;
      const it = new vscode.TreeItem(label, vscode.TreeItemCollapsibleState.Collapsed);
      it.description = n.cluster ? 'Extract to util' : this.mode === 'util' ? n.items[0]?.ruleId.replace(/\.[^.]*$/, '') : undefined;
      it.tooltip = n.cluster ? n.items[0]?.message : undefined;
      it.iconPath = new vscode.ThemeIcon(n.cluster ? 'copy' : this.mode === 'folder' ? 'folder' : 'lightbulb');
      return it;
    }
    const f = n.f;
    const it = new vscode.TreeItem(`${f.file}:${f.range.startLine}`, vscode.TreeItemCollapsibleState.None);
    const note = upgradeNote(f, this.installed());
    const base = this.mode === 'rule' || this.mode === 'util' ? f.message : `${utilMember(f.ruleId)}: ${f.message}`;
    it.description = note ? `${base} (${note})` : base;
    it.tooltip = f.snippet ? `${f.message}\n\n${f.snippet}` : f.message;
    it.command = { command: 'saropaUtils.revealFinding', title: 'Reveal', arguments: [f] };
    return it;
  }
}
