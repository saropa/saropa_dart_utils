'use strict';
const vscode = require('vscode');
const EXT_ID = 'saropa.saropa-utils';
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function waitFor(fn, what, ms = 60000) {
  const end = Date.now() + ms;
  for (;;) {
    const v = await fn();
    if (v) { return v; }
    if (Date.now() > end) { throw new Error(`timeout waiting for ${what}`); }
    await sleep(200);
  }
}
const ext = () => vscode.extensions.getExtension(EXT_ID);
const saropaDiags = () => vscode.languages.getDiagnostics().flatMap(([uri, ds]) => ds.filter((d) => /saropa/i.test(String(d.source ?? '')) || d.code !== undefined).map((d) => ({ uri, d })));
const wsRoot = () => vscode.workspace.workspaceFolders[0].uri;
module.exports = { vscode, EXT_ID, sleep, waitFor, ext, saropaDiags, wsRoot };
