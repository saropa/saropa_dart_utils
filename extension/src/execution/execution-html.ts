/** Execution screen HTML + client script (live progress driven by stderr JSON-lines events). */
import { buildShell } from '../webview/html-utils';
import { COMMON_JS } from '../webview/script-common';

const CSS = `.bar{max-width:640px;margin:var(--s3) 0}.kv{display:grid;grid-template-columns:max-content 1fr;gap:var(--s1) var(--s4);max-width:640px}
#file{font-family:var(--mono);word-break:break-all}`;

const SCRIPT = `${COMMON_JS}
const fmt = (ms) => { if (ms === undefined || ms === null) { return '--'; } const s = Math.round(ms / 1000);
  return s < 60 ? s + 's' : Math.floor(s / 60) + 'm ' + (s % 60) + 's'; };
for (const [id, a] of [['scan','scan'],['fix','fix'],['dupes','dupes']]) { $('b-' + id).addEventListener('click', () => send('start', { action: a })); }
$('cancel').addEventListener('click', () => send('cancel'));
function render(m) {
  const p = m.progress;
  for (const id of ['b-scan','b-fix','b-dupes']) { $(id).disabled = p.running; }
  $('cancel').disabled = !p.running;
  const pct = p.total > 0 ? Math.min(100, Math.round(p.done / p.total * 100)) : 0;
  $('fill').style.width = pct + '%';
  $('bar').setAttribute('aria-valuenow', String(pct));
  $('status').textContent = p.error ? 'Failed: ' + p.error : p.cancelled ? 'Cancelled.' : p.running ? 'Running ' + (p.action || '') + '...' : p.phase === 'done' ? 'Finished.' : 'Idle.';
  $('status').className = p.error ? 'err' : '';
  $('phase').textContent = p.phase || '-';
  $('count').textContent = p.total > 0 ? p.done + ' / ' + p.total + ' (' + pct + '%)' : String(p.done);
  $('file').textContent = p.file || '-';
  $('eta').textContent = p.running ? fmt(p.etaMs) : '-';
  $('elapsed').textContent = fmt(p.elapsedMs);
  $('cached').textContent = String(p.cached || 0);
  $('findings').textContent = String(m.findings);
  $('safety').textContent = m.safety;
  $('command').textContent = m.command || '-';
  if (!m.trusted) { $('status').textContent = 'Workspace not trusted: scanning is disabled. Use Manage Workspace Trust.'; $('status').className = 'err'; }
}
window.addEventListener('message', (ev) => {
  const m = ev.data;
  if (m.type === 'state') { render(m); }
  else if (m.type === 'notice') { $('status').textContent = m.text; }
  else if (m.type === 'error') { $('status').textContent = m.message; $('status').className = 'err'; }
});
send('ready');
`;

export function buildExecutionHtml(nonce: string, cspSource: string): string {
  const body = `
<h1>Saropa Scanner: Run</h1>
<div class="row">
  <button id="b-scan">Scan workspace</button><button id="b-fix" class="secondary">Fix (safe)</button>
  <button id="b-dupes" class="secondary">Find duplicates</button><button id="cancel" class="secondary" disabled>Cancel</button>
</div>
<div id="status" role="status" aria-live="polite">Idle.</div>
<div id="bar" class="bar" role="progressbar" aria-valuemin="0" aria-valuemax="100" aria-valuenow="0"><div id="fill"></div></div>
<div class="kv">
  <span class="muted">Phase</span><span id="phase">-</span>
  <span class="muted">Files</span><span id="count">0</span>
  <span class="muted">Current file</span><span id="file">-</span>
  <span class="muted">ETA</span><span id="eta">-</span>
  <span class="muted">Elapsed</span><span id="elapsed">-</span>
  <span class="muted">Cache hits</span><span id="cached">0</span>
  <span class="muted">Findings</span><span id="findings">0</span>
  <span class="muted">Fix safety</span><span id="safety">safe</span>
  <span class="muted">Command</span><span id="command" style="font-family:var(--mono);word-break:break-all">-</span>
</div>`;
  return buildShell({ title: 'Saropa Scanner Run', nonce, cspSource, css: CSS, body, script: SCRIPT });
}
