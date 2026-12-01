/** Pure report aggregation: summary cards, groupings, clusters, filtering. No vscode, no fs. */
import { clusterKey, isCluster, utilMember } from '../core/mapping';
import { findingMinVersion } from '../versions/needs-upgrade';
import { Finding } from '../core/types';
import { matchesAny } from '../exclude/exclude-glob';

export type SeverityFilter = 'all' | 'info' | 'warning';
export interface ReportFilter { severity: SeverityFilter; includeLowPriority: boolean }
export const DEFAULT_FILTER: ReportFilter = { severity: 'all', includeLowPriority: true };

export interface Group { key: string; count: number }
export interface ReportRow { ruleId: string; file: string; line: number; col: number; severity: string; kind: string; low: boolean; message: string;
  /** Minimum saropa_dart_utils version this finding needs (when the scanner says so). */
  minVersion?: string; /** Set by the panel: `needs upgrade to >= x`. */ note?: string }
export interface ClusterModel {
  key: string; count: number; message: string; suggestedUtil: string; importUri?: string;
  occurrences: { file: string; line: number }[];
}
export interface TrendPoint { t: string; total: number; replaceable: number; duplicate: number }
export interface ReportModel {
  filter: ReportFilter;
  summary: { total: number; files: number; fixable: number; lowPriority: number; warnings: number; infos: number; clusters: number;
    /** Findings a saropa_dart_utils member would replace (everything that is not a duplicate cluster member). */ opportunities: number };
  /** Opportunities per util member, largest first. */
  byUtil: Group[];
  /** Version/CLI lines filled in by the panel (kept out of the pure model). */
  meta?: { versionLine?: string; cliLine?: string; installed?: string };
  byRule: Group[]; byFolder: Group[]; byKind: Group[];
  rows: ReportRow[]; rowsTruncated: boolean;
  clusters: ClusterModel[];
  trend: TrendPoint[];
}

export const MAX_ROWS = 1000;

const count = (keys: string[]): Group[] => {
  const m = new Map<string, number>();
  for (const k of keys) { m.set(k, (m.get(k) ?? 0) + 1); }
  return [...m.entries()].map(([key, n]) => ({ key, count: n })).sort((a, b) => b.count - a.count || a.key.localeCompare(b.key));
};

/** Top two directory segments, so large projects group into a readable handful of folders. */
export function folderOf(file: string): string {
  const parts = file.replace(/\\/g, '/').split('/');
  return parts.length <= 1 ? '.' : parts.slice(0, Math.min(2, parts.length - 1)).join('/');
}

function clusterModels(fs: Finding[]): ClusterModel[] {
  const by = new Map<string, Finding[]>();
  for (const f of fs.filter(isCluster)) {
    const k = clusterKey(f);
    by.set(k, [...(by.get(k) ?? []), f]);
  }
  return [...by.entries()].map(([key, items]) => {
    const first = items[0];
    return { key, count: items.length, message: first.message, suggestedUtil: first.fix?.edits[0]?.newText || first.message,
      importUri: first.fix?.addImports?.[0],
      occurrences: items.flatMap((f) => [{ file: f.file, line: f.range.startLine },
        ...(f.related ?? []).map((r) => ({ file: r.file, line: r.range.startLine }))]).slice(0, 50) };
  }).sort((a, b) => b.count - a.count);
}

export function applyFilter(all: Finding[], filter: ReportFilter, lowGlobs: string[]): { f: Finding; low: boolean }[] {
  return all.map((f) => ({ f, low: matchesAny(lowGlobs, f.file) }))
    .filter(({ f, low }) => (filter.severity === 'all' || f.severity === filter.severity) && (filter.includeLowPriority || !low));
}

export function buildReport(all: Finding[], filter: ReportFilter, lowGlobs: string[], trend: TrendPoint[]): ReportModel {
  const kept = applyFilter(all, filter, lowGlobs);
  const fs = kept.map((k) => k.f);
  const rows = kept.slice(0, MAX_ROWS).map(({ f, low }) => ({ ruleId: f.ruleId, file: f.file, line: f.range.startLine,
    col: f.range.startCol, severity: f.severity, kind: f.kind, low, message: f.message, minVersion: findingMinVersion(f) }));
  return {
    filter,
    summary: { total: fs.length, files: new Set(fs.map((f) => f.file)).size, fixable: fs.filter((f) => f.fix).length,
      lowPriority: kept.filter((k) => k.low).length, warnings: fs.filter((f) => f.severity === 'warning').length,
      infos: fs.filter((f) => f.severity === 'info').length, clusters: new Set(fs.filter(isCluster).map(clusterKey)).size,
      opportunities: fs.filter((f) => !isCluster(f)).length },
    byUtil: count(fs.filter((f) => !isCluster(f)).map((f) => utilMember(f.ruleId))).slice(0, 50),
    byRule: count(fs.map((f) => f.ruleId)).slice(0, 50),
    byFolder: count(fs.map((f) => folderOf(f.file))).slice(0, 50),
    byKind: count(fs.map((f) => f.kind)),
    rows, rowsTruncated: kept.length > MAX_ROWS,
    clusters: clusterModels(fs).slice(0, 100), trend,
  };
}
