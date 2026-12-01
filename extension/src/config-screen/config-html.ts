/** Config screen HTML (editor-tab webview). Content is filled by config-script.ts via textContent. */
import { buildShell } from '../webview/html-utils';
import { configScript } from './config-script';

const CSS = `
.grid{display:grid;grid-template-columns:max-content 1fr;gap:var(--s2) var(--s4);align-items:center;max-width:760px}
label{color:var(--fg)} textarea{width:100%;min-height:90px;font-family:var(--mono)}
.list li{display:flex;justify-content:space-between;gap:var(--s3);padding:var(--s1) 0;border-bottom:1px solid var(--border);list-style:none}
ul.list{padding:0;margin:var(--s2) 0;max-width:760px}
#notice{min-height:1.4em}
`;

export function buildConfigHtml(nonce: string, cspSource: string): string {
  const body = `
<h1>Saropa Scanner: Settings</h1><div id="notice" role="status" class="muted"></div>
<h2>Scanner</h2>
<div class="grid">
  <label for="minConfidence">Minimum confidence (0-1)</label><input id="minConfidence" type="number" min="0" max="1" step="0.05">
  <label for="safetyLevel">Bulk fix safety level</label><select id="safetyLevel"><option value="safe">safe</option><option value="review">review</option></select>
  <label for="jobs">Parallel jobs (0 = auto)</label><input id="jobs" type="number" min="0" max="64">
  <label for="scanOnSave">Scan on save</label><input id="scanOnSave" type="checkbox">
  <label for="lowPriorityMode">Tests / examples</label>
  <select id="lowPriorityMode"><option value="low">low priority (report separately)</option><option value="skip">skip</option><option value="normal">treat as normal</option></select>
  <label for="lowPriorityGlobs">Low-priority globs (one per line)</label><textarea id="lowPriorityGlobs" spellcheck="false"></textarea>
</div>
<div class="row"><button id="save">Save settings</button><span id="saved" class="muted"></span></div>
<h2>Excluded files and folders</h2>
<div class="row"><input id="glob" type="text" size="40" placeholder="e.g. lib/generated/** or **/*.freezed.dart" aria-label="Exclude glob">
<button id="add">Add</button><span id="preview" class="muted" role="status"></span></div>
<div class="muted" id="fileInfo"></div>
<ul class="list" id="excludes"></ul>`;
  return buildShell({ title: 'Saropa Scanner Settings', nonce, cspSource, css: CSS, body, script: configScript() });
}
