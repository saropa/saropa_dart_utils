/** Pure grouping for the findings tree (no vscode import): two peer sections, each grouped by the chosen mode. */
import { clusterKey, groupBy, isCluster, utilMember } from '../core/mapping';
import { Finding } from '../core/types';
import { folderOf } from '../report/report-model';

/** `util` groups utils opportunities by util member (and repeated code by cluster). `cluster` is kept for stored state of older builds. */
export type GroupMode = 'util' | 'rule' | 'folder' | 'kind' | 'cluster';
export const GROUP_MODES: readonly GroupMode[] = ['util', 'rule', 'folder', 'kind', 'cluster'];
/** Modes offered in the picker (`cluster` is implied by `util` for the repeated-code section). */
export const PICKABLE_MODES: readonly GroupMode[] = ['util', 'rule', 'folder', 'kind'];
export const DEFAULT_GROUP: GroupMode = 'util';
export const isGroupMode = (v: unknown): v is GroupMode => GROUP_MODES.includes(v as GroupMode);

export interface GroupNode { t: 'group'; label: string; items: Finding[]; cluster: boolean }
export interface SectionNode { t: 'section'; id: 'utils' | 'repeated'; label: string; count: number; groups: GroupNode[] }
export type Node = SectionNode | GroupNode | { t: 'finding'; f: Finding };

export { utilMember };

/** Pure: the top-level groups for a mode, largest first. Cluster mode lists only duplicate clusters. */
export function buildGroups(all: Finding[], mode: GroupMode): GroupNode[] {
  const cluster = mode === 'cluster';
  const pool = cluster ? all.filter(isCluster) : all;
  const key = (f: Finding): string => {
    switch (mode) {
      case 'util': return utilMember(f.ruleId);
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

/** Utils section first, repeated code second (same prominence); a section with no findings is omitted. The mode applies to both. */
export function buildSections(all: Finding[], mode: GroupMode): SectionNode[] {
  const utils = all.filter((f) => !isCluster(f));
  const repeated = all.filter(isCluster);
  const utilMode: GroupMode = mode === 'cluster' ? 'util' : mode;
  const repMode: GroupMode = mode === 'util' || mode === 'cluster' ? 'cluster' : mode;
  const out: SectionNode[] = [];
  if (utils.length) { out.push({ t: 'section', id: 'utils', label: 'saropa_dart_utils opportunities', count: utils.length, groups: buildGroups(utils, utilMode) }); }
  if (repeated.length) {
    const groups = buildGroups(repeated, repMode).map((g) => ({ ...g, cluster: true }));
    out.push({ t: 'section', id: 'repeated', label: 'Repeated code', count: new Set(repeated.map(clusterKey)).size, groups });
  }
  return out;
}

export const placesLabel = (n: number): string => `${n} place${n === 1 ? '' : 's'}`;
