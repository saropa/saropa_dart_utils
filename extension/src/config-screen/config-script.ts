/** Client script for the Config screen (string executed inside the webview). */
import { COMMON_JS } from '../webview/script-common';

export function configScript(): string {
  return `${COMMON_JS}
const f = ['minConfidence','safetyLevel','jobs','scanOnSave','lowPriorityMode','lowPriorityGlobs'];
let settings = {};
function fill(s) {
  settings = s;
  $('minConfidence').value = s.minConfidence; $('safetyLevel').value = s.safetyLevel; $('jobs').value = s.jobs;
  $('scanOnSave').checked = s.scanOnSave; $('lowPriorityMode').value = s.lowPriorityMode;
  $('lowPriorityGlobs').value = s.lowPriorityGlobs.join('\\n');
}
function renderExcludes(list, fileCount, truncated) {
  const ul = $('excludes'); clear(ul);
  $('fileInfo').textContent = fileCount + ' Dart files indexed' + (truncated ? ' (capped; counts are a lower bound)' : '') + '.';
  if (!list.length) { ul.append(el('li', { class: 'muted', text: 'No excludes.' })); }
  for (const e of list) {
    ul.append(el('li', {}, [
      el('span', {}, [el('code', { text: e.glob }), el('span', { class: 'muted', text: '  matches ' + e.count + ' file(s)' })]),
      el('button', { class: 'secondary', text: 'Remove', 'aria-label': 'Remove ' + e.glob, onclick: () => send('removeExclude', { glob: e.glob }) }),
    ]));
  }
}
let previewTimer;
$('glob').addEventListener('input', () => {
  clearTimeout(previewTimer);
  previewTimer = setTimeout(() => { const g = $('glob').value.trim(); if (g) { send('previewExclude', { glob: g }); } else { $('preview').textContent = ''; } }, 250);
});
$('glob').addEventListener('keydown', (e) => { if (e.key === 'Enter') { $('add').click(); } });
$('add').addEventListener('click', () => { send('addExclude', { glob: $('glob').value }); });
$('save').addEventListener('click', () => {
  send('save', { settings: {
    minConfidence: Number($('minConfidence').value), safetyLevel: $('safetyLevel').value, jobs: Number($('jobs').value),
    scanOnSave: $('scanOnSave').checked, lowPriorityMode: $('lowPriorityMode').value,
    lowPriorityGlobs: $('lowPriorityGlobs').value.split(/\\r?\\n/).map((x) => x.trim()).filter(Boolean),
  } });
});
window.addEventListener('message', (ev) => {
  const m = ev.data;
  if (m.type === 'state') { fill(m.settings); renderExcludes(m.excludes, m.fileCount, m.truncated); $('glob').value = ''; $('preview').textContent = ''; }
  else if (m.type === 'preview') {
    const p = $('preview'); p.className = m.ok ? 'muted' : 'err';
    p.textContent = m.ok ? 'Matches ' + m.count + ' file(s)' : m.error;
  } else if (m.type === 'notice') { const n = $('notice'); n.className = m.level === 'error' ? 'err' : m.level === 'warn' ? 'warn' : 'ok'; n.textContent = m.text; }
  else if (m.type === 'error') { const n = $('notice'); n.className = 'err'; n.textContent = m.message; }
});
send('ready');
`;
}
