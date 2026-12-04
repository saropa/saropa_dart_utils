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
  /** `null` for duplicate clusters (no automatic fix). */
  fix?: Fix | null;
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
  /** Pass `--no-log` so a partial (single-file) scan never overwrites the project's `.saropa_scan/` log. */
  noLog?: boolean;
  /** dupes only: false passes `--no-complexity-weight` (rank clusters by size only). */
  complexityWeight?: boolean;
}
export type FixComment = 'off' | 'brief' | 'full';
export type FixCommitPer = 'rule' | 'cluster' | 'run';
export interface FixOptions extends ScanOptions {
  safety: 'safe' | 'review'; dryRun?: boolean;
  /** Provenance comment left at each fixed site (`--comment`). */
  comment?: FixComment;
  /** When true commits applied fixes (`--git --commit-per X`); otherwise `--no-git` so the CLI never runs git. */
  git?: boolean;
  commitPer?: FixCommitPer;
}
/** `summary` of `scan|dupes --format json` (tool/scanner). */
export interface ScanSummary {
  total: number; filesScanned: number; fixable: number;
  bySeverity: Record<string, number>; byRule: Record<string, number>;
}
export interface ScanResult {
  findings: Finding[]; exitCode: number; stderr: string;
  summary?: ScanSummary;
  /** Findings hidden by the CLI's confidence display threshold (`done` progress event); 0 when unknown. */
  hidden?: number;
}
export interface FixResult { exitCode: number; stdout: string; stderr: string; summary?: Record<string, unknown> }

/** Thrown when the CLI exits 130/143 (SIGINT/SIGTERM) so callers treat the run as cancelled, not failed. */
export class ScanCancelledError extends Error {
  constructor() { super('cancelled'); this.name = 'ScanCancelledError'; }
}
/** Thrown when another scan held the scanner's lock for the whole wait: nothing is wrong, the command can be retried. */
export class ScannerBusyError extends Error {
  constructor(message: string) { super(message); this.name = 'ScannerBusyError'; }
}
export interface CancelToken { readonly cancelled: boolean; onCancel(cb: () => void): void }
/** Receives one raw stderr line per progress event (already parsed by the client). */
export type ProgressSink = (event: import('../progress/progress-events').ProgressEvent) => void;

/** Thin boundary to the Dart CLI so everything else is testable without Dart. */
export interface ScannerClient {
  scan(opts: ScanOptions, token: CancelToken, onProgress?: ProgressSink): Promise<ScanResult>;
  dupes(opts: ScanOptions, token: CancelToken, onProgress?: ProgressSink): Promise<ScanResult>;
  fix(opts: FixOptions, token: CancelToken, onProgress?: ProgressSink): Promise<FixResult>;
  /** `--version`; optional so existing client overrides stay valid. */
  version?(root: string, token: CancelToken): Promise<string>;
  /** `catalog --refresh`; resolves with combined output. */
  refreshCatalog(workspaceRoot: string, token: CancelToken): Promise<string>;
  /** `exclude list|add|remove` edit saropa_scan.yaml; list resolves with the globs. */
  excludeList(workspaceRoot: string, token: CancelToken): Promise<string[]>;
  excludeAdd(workspaceRoot: string, glob: string, token: CancelToken): Promise<void>;
  excludeRemove(workspaceRoot: string, glob: string, token: CancelToken): Promise<void>;
  /** `doctor --json`: resolves with the raw JSON text. */
  doctor(workspaceRoot: string, token: CancelToken): Promise<string>;
  /** `explain <file>:<line>` (or a rule id): resolves with the CLI's text explanation. */
  explain(workspaceRoot: string, target: string, token: CancelToken): Promise<string>;
}
