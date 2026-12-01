/** HTML shell + escaping for webviews. Pages are built in TS template strings, never read from disk. */
import { buildWebviewCsp } from './webview-csp';
import { TOKENS_CSS } from './tokens';

export function escapeHtml(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}

export interface ShellParts {
  title: string; nonce: string; cspSource: string; css: string; body: string; script: string;
}

/** Full document with CSP meta, tokenised theme CSS and one nonce-guarded script. No inline `on*` handlers. */
export function buildShell(p: ShellParts): string {
  const csp = buildWebviewCsp(p.nonce, p.cspSource);
  return `<!DOCTYPE html>
<html lang="en"><head><meta charset="UTF-8">
<meta http-equiv="Content-Security-Policy" content="${csp}">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>${escapeHtml(p.title)}</title>
<style nonce="${p.nonce}">${TOKENS_CSS}${p.css}</style></head>
<body>${p.body}
<script nonce="${p.nonce}">${p.script}</script></body></html>`;
}
