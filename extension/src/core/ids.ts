/** Stable identifiers. The extension id follows the suite pattern `saropa.saropa-<tool>`. */
import { Finding } from './types';

export const EXTENSION_ID = 'saropa.saropa-utils';
export const VIEW_ID = 'saropaUtils.findings';

/** Default of the `saropaUtils.command` setting (the `dart run` fallback); package.json contributes the same value. */
export const DEFAULT_SCAN_COMMAND = 'dart run saropa_scan:saropa_scan';

/** Internal command behind the "Copy Diagnostics" button on scanner warnings; not contributed, so it stays out of the palette. */
export const COPY_DIAGNOSTICS_COMMAND = 'saropaUtils.copyScannerDiagnostics';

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
