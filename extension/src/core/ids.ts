/** Stable identifiers. The extension id follows the suite pattern `saropa.saropa-<tool>`. */
import { Finding } from './types';

export const EXTENSION_ID = 'saropa.saropa-utils';
export const VIEW_ID = 'saropaUtils.findings';

/**
 * Cross-extension command ids. Public surface: never rename, only add (see ScannerApi docs).
 * Arguments are plain data: `{ id: string }` for findings, a `vscode.Uri` or workspace-relative path for files.
 */
export const DEEP_LINKS = {
  revealFinding: 'saropaUtils.revealFinding',
  fixFinding: 'saropaUtils.fixFinding',
  scanFile: 'saropaUtils.scanFile',
  openReport: 'saropaUtils.openReport',
} as const;

/** Stable per-occurrence id: rule, file and start position (workspace-relative, forward slashes). */
export function findingId(f: Pick<Finding, 'ruleId' | 'file' | 'range'>): string {
  return `${f.ruleId}|${f.file}|${f.range.startLine}:${f.range.startCol}`;
}
