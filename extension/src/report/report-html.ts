/** Report screen HTML + client script. All scanned content is rendered via textContent. */
import { buildShell } from '../webview/html-utils';
import { COMMON_JS } from '../webview/script-common';

const CSS = `.tbl{max-width:900px} td.n{width:4em;text-align:right} .low{opacity:.7} .tag{font-size:.85em;color:var(--muted)}
details{margin:var(--s2) 0} svg{max-width:640px;width:100%;height:120px} polyline{fill:none;stroke:var(--accent);stroke-width:2}
.bar{height:6px;margin-top:2px}`;

const SCRIPT = `${COMMON_JS}
let model;
const sev = $('sev'), low = $('low');
function sendFilter() { send('filter', { filter: { severity: sev.value, includeLowPriority: low.checked } }); }
sev.addEventListener('change', sendFilter); low.addEventListener('change', sendFilter);
$('refresh').addEventListener('click', () => send('refresh'));
for (const f of ['json', 'md', 'csv']) { $('x-' + f).addEventListener('click', () => send('export', { format: f })); }
const link = (text, file, line, col) => el('button', { class: 'link', text, onclick: () => send('open', { file, line, col: col || 1 }) });
function card(label, n) { return el('div', { class: 'card' }, [el('div', { class: 'n', text: String(n) }), el('div', { class: 'muted', text: label })]); }
function groupTable(id, list) {
  const t = $(id); clear(t);
  const max = Math.max(1, ...list.map((g) => g.count));
  if (!list.length) { t.append(el('tr', {}, [el('td', { class: 'muted', text: 'None' })])); }
  for (const g of list) {
    const bar = el('div', { class: 'bar' }, [el('div', { style: 'width:' + Math.round(g.count / max * 100) + '%' })]);
    t.append(el('tr', {}, [el('td', { text: g.key }), el('td', { class: 'n', text: String(g.count) }), el('td', { style: 'width:30%' }, [bar])]));
  }
}
function clusters(list) {
  const box = $('clusters'); clear(box);
  if (!list.length) { box.append(el('div', { class: 'muted', text: 'No repeated-code clusters. Run "Saropa Utils: Find repeated code" (also useful when saropa_dart_utils is not a dependency).' })); }
  for (const c of list) {
    const occ = c.occurrences.map((o) => el('div', {}, [link(o.file + ':' + o.line, o.file, o.line)]));
    box.append(el('details', {}, [
      el('summary', { text: c.count + 'x  ' + c.suggestedUtil }),
      el('div', { class: 'muted', text: c.importUri ? 'Suggested util import: ' + c.importUri : c.message }), ...occ,
    ]));
  }
}
function rows(list, truncated) {
  const t = $('rows'); clear(t);
  for (const r of list.filter((x) => x.kind !== 'duplicate' && x.kind !== 'near-duplicate')) {
    t.append(el('tr', { class: r.low ? 'low' : '' }, [
      el('td', { class: r.severity === 'warning' ? 'warn' : '', text: r.severity }), el('td', { text: r.ruleId }),
      el('td', {}, [link(r.file + ':' + r.line, r.file, r.line, r.col)]), el('td', { text: r.message + (r.note ? ' (' + r.note + ')' : '') + (r.low ? ' [low priority]' : '') }),
    ]));
  }
  $('trunc').textContent = truncated ? 'Showing the first ' + list.length + ' findings; use Export for all.' : '';
}
function trend(points) {
  const svg = $('trend'); clear(svg);
  if (points.length < 2) { $('trendNote').textContent = 'Not enough history yet (needs two runs in .saropa_scan/history).'; return; }
  const max = Math.max(1, ...points.map((p) => p.total));
  const pts = points.map((p, i) => (i / (points.length - 1) * 600 + 10) + ',' + (110 - p.total / max * 100)).join(' ');
  const ns = 'http://www.w3.org/2000/svg';
  const pl = document.createElementNS(ns, 'polyline'); pl.setAttribute('points', pts); svg.append(pl);
  const first = points[0].total, last = points[points.length - 1].total;
  $('trendNote').textContent = 'Findings: ' + first + ' -> ' + last + ' over ' + points.length + ' runs (' + (last <= first ? 'improving' : 'growing') + ').';
}
function render(m) {
  model = m; const s = m.summary;
  sev.value = m.filter.severity; low.checked = m.filter.includeLowPriority;
  const c = $('cards'); clear(c);
  [['saropa_dart_utils opportunities', s.opportunities], ['Repeated-code clusters', s.clusters], ['Files', s.files], ['Fixable', s.fixable], ['Warnings', s.warnings], ['Low priority', s.lowPriority]]
    .forEach(([l, n]) => c.append(card(l, n)));
  $('headline').textContent = 'Saropa Utils: ' + s.opportunities + ' opportunit' + (s.opportunities === 1 ? 'y' : 'ies') + ' to use saropa_dart_utils, ' + s.clusters + ' repeated-code cluster' + (s.clusters === 1 ? '' : 's');
  $('versionLine').textContent = (m.meta && m.meta.versionLine) || '';
  $('cliLine').textContent = (m.meta && m.meta.cliLine) || '';
  groupTable('byUtil', m.byUtil); groupTable('byRule', m.byRule); groupTable('byFolder', m.byFolder); groupTable('byKind', m.byKind);
  clusters(m.clusters); rows(m.rows, m.rowsTruncated); trend(m.trend);
}
window.addEventListener('message', (ev) => {
  const m = ev.data;
  if (m.type === 'report') { render(m.model); }
  else if (m.type === 'notice') { $('notice').textContent = m.text; }
  else if (m.type === 'error') { $('notice').textContent = m.message; }
});
send('ready');
`;

export function buildReportHtml(nonce: string, cspSource: string): string {
  const body = `
<h1 id="headline">Saropa Utils: Report</h1>
<div id="versionLine" class="muted"></div><div id="cliLine" class="muted"></div>
<div class="row">
  <label for="sev">Severity</label><select id="sev"><option value="all">all</option><option value="warning">warning</option><option value="info">info</option></select>
  <label><input id="low" type="checkbox" checked> include low-priority (tests/examples)</label>
  <button id="refresh" class="secondary">Refresh</button>
  <button id="x-json" class="secondary">Export JSON</button><button id="x-md" class="secondary">Export Markdown</button><button id="x-csv" class="secondary">Export CSV</button>
</div>
<div id="notice" class="muted" role="status"></div>
<div id="cards" class="cards"></div>
<h2>saropa_dart_utils opportunities</h2>
<table class="tbl" id="byUtil"></table>
<div id="trunc" class="muted"></div>
<table class="tbl"><thead><tr><th>Severity</th><th>Util</th><th>Location</th><th>Message</th></tr></thead><tbody id="rows"></tbody></table>
<h2>Repeated code</h2><div id="clusters"></div>
<h2>By rule</h2><table class="tbl" id="byRule"></table>
<h2>By folder</h2><table class="tbl" id="byFolder"></table>
<h2>By kind</h2><table class="tbl" id="byKind"></table>
<h2>Adoption trend</h2><svg id="trend" viewBox="0 0 620 120" role="img" aria-label="Findings over time"></svg><div id="trendNote" class="muted"></div>`;
  return buildShell({ title: 'Saropa Utils Report', nonce, cspSource, css: CSS, body, script: SCRIPT });
}
