/** Contract types mirrored from plans/scanner/ARCHITECTURE.md. Lines/cols are 1-based. */
export interface Range1 { startLine: number; startCol: number; endLine: number; endCol: number }
export type Safety = 'safe' | 'review' | 'unsafe';
export interface Edit { file: string; range: Range1; newText: string }
export interface Fix { safety: Safety; edits: Edit[]; addImports?: string[] }
export interface Related { file: string; range: Range1; message?: string }
export interface Finding {
  kind: string;
  ruleId: string;
  file: string;
  range: Range1;
  severity: 'info' | 'warning';
  message: string;
  snippet?: string;
  hash?: string;
  fix?: Fix;
  related?: Related[];
  confidence?: number;
}

/** 0-based range as used by VS Code. */
export interface Range0 { startLine: number; startChar: number; endLine: number; endChar: number }
export interface TextEdit0 { range: Range0; newText: string }

export type LowPriorityMode = 'skip' | 'low' | 'normal';
export type ScanAction = 'scan' | 'fix' | 'dupes';

export interface ScanOptions {
  workspaceRoot: string;
  /** Single file (relative or absolute) for incremental scans. */
  file?: string;
  changedSince?: string;
  minConfidence: number;
  exclude: string[];
  /** Parallel isolates; 0 or undefined lets the CLI pick (cores-1). */
  jobs?: number;
  lowPriority?: LowPriorityMode;
}
export interface FixOptions extends ScanOptions { safety: 'safe' | 'review'; dryRun?: boolean }
export interface ScanResult { findings: Finding[]; exitCode: number; stderr: string }
export interface FixResult { exitCode: number; stdout: string; stderr: string }
export interface CancelToken { readonly cancelled: boolean; onCancel(cb: () => void): void }
/** Receives one raw stderr line per progress event (already parsed by the client). */
export type ProgressSink = (event: import('../progress/progress-events').ProgressEvent) => void;

/** Thin boundary to the Dart CLI so everything else is testable without Dart. */
export interface ScannerClient {
  scan(opts: ScanOptions, token: CancelToken, onProgress?: ProgressSink): Promise<ScanResult>;
  dupes(opts: ScanOptions, token: CancelToken, onProgress?: ProgressSink): Promise<ScanResult>;
  fix(opts: FixOptions, token: CancelToken, onProgress?: ProgressSink): Promise<FixResult>;
  /** `catalog --refresh`; resolves with combined output. */
  refreshCatalog(workspaceRoot: string, token: CancelToken): Promise<string>;
  /** `exclude list|add|remove` edit saropa_scan.yaml; list resolves with the globs. */
  excludeList(workspaceRoot: string, token: CancelToken): Promise<string[]>;
  excludeAdd(workspaceRoot: string, glob: string, token: CancelToken): Promise<void>;
  excludeRemove(workspaceRoot: string, glob: string, token: CancelToken): Promise<void>;
  /** The exact command line that would be spawned for `args` (shown in the Execution screen), or the validation error. */
  previewCommand?(workspaceRoot: string, action: ScanAction): string;
}
