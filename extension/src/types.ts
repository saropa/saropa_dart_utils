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

export interface ScanOptions {
  workspaceRoot: string;
  /** Single file (relative or absolute) for incremental scans. */
  file?: string;
  changedSince?: string;
  minConfidence: number;
  exclude: string[];
}
export interface ScanResult { findings: Finding[]; exitCode: number; stderr: string }
export interface CancelToken { readonly cancelled: boolean; onCancel(cb: () => void): void }

/** Thin boundary to the Dart CLI so everything else is testable without Dart. */
export interface ScannerClient {
  scan(opts: ScanOptions, token: CancelToken): Promise<ScanResult>;
  /** `catalog --refresh`; resolves with combined output. */
  refreshCatalog(workspaceRoot: string, token: CancelToken): Promise<string>;
}
