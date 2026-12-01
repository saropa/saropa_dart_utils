/** CSP and nonce helpers shared by every webview (modelled on saropa_drift_advisor webview-csp). No vscode import. */
import { randomBytes } from 'crypto';

/** Cryptographically random nonce (never Math.random). */
export function getNonce(): string {
  return randomBytes(16).toString('base64');
}

/** Strict CSP: no remote content, scripts only by nonce, styles by nonce. */
export function buildWebviewCsp(nonce: string, cspSource: string): string {
  return [
    "default-src 'none'",
    `img-src ${cspSource} data:`,
    `font-src ${cspSource}`,
    `style-src 'nonce-${nonce}'`,
    `script-src 'nonce-${nonce}'`,
  ].join('; ');
}
