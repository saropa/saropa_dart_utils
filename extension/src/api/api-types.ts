/**
 * Public, versioned API returned by `activate()` (consume with
 * `vscode.extensions.getExtension<ScannerApi>('saropa.saropa-dart-scanner')?.exports`).
 * Plain data only: no service, store or vscode objects other than the Event. Additive changes keep
 * `apiVersion`; any breaking change bumps it. Check `apiVersion` before use.
 */
import type { Event } from 'vscode';

export const SCANNER_API_VERSION = 1;

export type ScannerSafety = 'safe' | 'review' | 'unsafe';

/** One finding. Lines and columns are 1-based. */
export interface ScannerFinding {
  /** Stable per-occurrence id; accepted by the `saropaScanner.revealFinding` / `.fixFinding` commands as `{ id }`. */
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
  /** Fires after a run changes the findings. */
  readonly onDidChange: Event<void>;
}
