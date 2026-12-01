/** Pure grouping for the findings tree: by rule, folder, kind or duplicate cluster (no vscode import). */
import { clusterKey, groupBy, isCluster } from '../core/mapping';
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

