/** Builds the public ScannerApi from internal services. vscode-free (the Event comes in from the caller). */
import type { Event } from 'vscode';
import { findingId } from '../core/ids';
import { clusterKey, isCluster } from '../core/mapping';
import { FindingStore } from '../core/store';
import { Finding } from '../core/types';
import { ScanService } from '../scan/scan-service';
import { findingMinVersion } from '../versions/needs-upgrade';
import { emptyVersionInfo } from '../versions/version-info';
import { SCANNER_API_VERSION, ScannerApi, ScannerFinding, ScannerFindingFilter, ScannerSummary, UtilsVersionInfo } from './api-types';

export function toApiFinding(f: Finding, root?: string): ScannerFinding {
  const minVersion = findingMinVersion(f);
  return {
    id: findingId(f), kind: f.kind, ruleId: f.ruleId, file: f.file,
    line: f.range.startLine, column: f.range.startCol, endLine: f.range.endLine, endColumn: f.range.endCol,
    severity: f.severity, message: f.message, confidence: f.confidence,
    fixable: !!f.fix, fixSafety: f.fix?.safety, clusterId: isCluster(f) ? clusterKey(f) : undefined,
    ...(minVersion ? { needsUpgrade: { minVersion } } : {}), ...(root ? { root } : {}),
  };
}

export interface ApiDeps {
  store: FindingStore;
  service: ScanService;
  version: string;
  onDidChange: Event<void>;
  /** Fresh version info; omitted in tests (an empty result is returned). */
  versionInfo?: () => Promise<UtilsVersionInfo>;
  /** Scanned workspace folder (absolute); exposed as `root` on every finding. */
  root?: () => string;
}

export function createScannerApi(d: ApiDeps): ScannerApi {
  const getFindings = (filter?: ScannerFindingFilter): readonly ScannerFinding[] => d.store.all()
    .filter((f) => (!filter?.file || f.file === filter.file) && (!filter?.ruleId || f.ruleId === filter.ruleId) &&
      (!filter?.kind || f.kind === filter.kind) && (!filter?.fixableOnly || !!f.fix))
    .map((f) => Object.freeze(toApiFinding(f, d.root?.())));
  const getSummary = (): ScannerSummary => {
    const all = d.store.all();
    return { total: all.length, files: d.store.files().length, fixable: all.filter((f) => f.fix).length,
      warnings: all.filter((f) => f.severity === 'warning').length, infos: all.filter((f) => f.severity === 'info').length,
      clusters: new Set(all.filter(isCluster).map(clusterKey)).size, running: d.service.isRunning };
  };
  return Object.freeze({
    apiVersion: SCANNER_API_VERSION,
    getVersion: () => d.version,
    getFindings,
    getSummary,
    async runScan(options?: { readonly file?: string }): Promise<boolean> {
      await d.service.run('scan', options?.file);
      const p = d.service.progress;
      return !p.error && !p.cancelled;
    },
    getUtilsVersionInfo: async () => (d.versionInfo ? d.versionInfo() : emptyVersionInfo()),
    onDidChange: d.onDidChange,
  });
}
