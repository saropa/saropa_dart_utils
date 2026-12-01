/**
 * Public, versioned API returned by `activate()` (consume with
 * `vscode.extensions.getExtension<ScannerApi>('saropa.saropa-utils')?.exports`).
 * Plain data only: no service, store or vscode objects other than the Event. Additive changes keep
 * `apiVersion`; any breaking change bumps it. Check `apiVersion` before use.
 */
import type { Event } from 'vscode';
import type { ProjectUtilsInfo, UtilsVersionInfo } from '../versions/version-info';

export type { ProjectUtilsInfo, UtilsVersionInfo };

export const SCANNER_API_VERSION = 1;

export type ScannerSafety = 'safe' | 'review' | 'unsafe';

/** One finding. Lines and columns are 1-based. */
export interface ScannerFinding {
  /** Stable per-occurrence id; accepted by the `saropaUtils.revealFinding` / `.fixFinding` commands as `{ id }`. */
  readonly id: string;
  readonly kind: string;
  readonly ruleId: string;
  /** Workspace-relative path with forward slashes. */
  readonly file: string;
  readonly line: number;
  readonly column: number;
  readonly endLine: number;
  readonly endColumn: number;
  readonly severity: 'info' | 'warning';
  readonly message: string;
  readonly confidence?: number;
  readonly fixable: boolean;
  readonly fixSafety?: ScannerSafety;
  /** Set when the util needs a newer saropa_dart_utils than the project has installed (optional; `apiVersion` stays 1). */
  readonly needsUpgrade?: { readonly minVersion: string };
  /** Absolute folder `file` is relative to (the workspace folder that was scanned). Optional; for multi-root consumers. */
  readonly root?: string;
  /** Set for duplicate-cluster members (shared by every member of one cluster). */
  readonly clusterId?: string;
}

export interface ScannerFindingFilter {
  readonly file?: string;
  readonly ruleId?: string;
  readonly kind?: string;
  readonly fixableOnly?: boolean;
}

export interface ScannerSummary {
  readonly total: number;
  readonly files: number;
  readonly fixable: number;
  readonly warnings: number;
  readonly infos: number;
  readonly clusters: number;
  readonly running: boolean;
}

export interface ScannerApi {
  readonly apiVersion: typeof SCANNER_API_VERSION;
  /** Extension version string. */
  getVersion(): string;
  /** Snapshot of the current findings (a fresh array of readonly plain objects). */
  getFindings(filter?: ScannerFindingFilter): readonly ScannerFinding[];
  getSummary(): ScannerSummary;
  /**
   * Run a scan: the whole workspace, or one workspace-relative file. Resolves true when the run finished,
   * false when it failed, was cancelled, or workspace trust is missing.
   */
  runScan(options?: { readonly file?: string }): Promise<boolean>;
  /**
   * Version sync: which pubspecs depend on saropa_dart_utils, the resolved versions, the version the scanner catalog was built
   * for, and (only when the opt-in pub.dev lookup is on) the latest published version. Plain data; additive, so `apiVersion` stays 1.
   */
  getUtilsVersionInfo(): Promise<UtilsVersionInfo>;
  /** Fires after a run changes the findings. */
  readonly onDidChange: Event<void>;
}
