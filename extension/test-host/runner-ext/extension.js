'use strict';
// Runs INSIDE the real extension host: loads mocha, runs HOSTTEST_TESTS/*.test.js, writes JSON to HOSTTEST_OUT.
const fs = require('fs');
const path = require('path');
const vscode = require('vscode');

exports.activate = async function activate() {
  const out = process.env.HOSTTEST_OUT;
  if (!out) { return; }                      // inert unless the harness asked for a run
  const started = Date.now();
  const results = { host: { vscodeVersion: vscode.version, appName: vscode.env.appName, uiKind: vscode.UIKind[vscode.env.uiKind],
    isTrusted: vscode.workspace.isTrusted, nodeVersion: process.version, pid: process.pid }, tests: [], error: null };
  try {
    const Mocha = require(process.env.HOSTTEST_MOCHA);
    const mocha = new Mocha({ ui: 'bdd', timeout: 90000, reporter: function () {} });
    const dir = process.env.HOSTTEST_TESTS;
    const only = process.env.HOSTTEST_FILES ? process.env.HOSTTEST_FILES.split(',') : null;
    for (const f of fs.readdirSync(dir).filter((n) => n.endsWith('.test.js')).sort()) {
      if (!only || only.includes(f)) { mocha.addFile(path.join(dir, f)); }
    }
    await new Promise((resolve) => {
      const runner = mocha.run(() => resolve());
      const rec = (t, state, err) => results.tests.push({ title: t.fullTitle(), state, ms: t.duration, error: err ? String(err.stack || err.message || err) : undefined });
      runner.on('pass', (t) => rec(t, 'pass'));
      runner.on('fail', (t, e) => rec(t, 'fail', e));
      runner.on('pending', (t) => rec(t, 'skip'));
    });
  } catch (e) { results.error = String(e && e.stack || e); }
  results.totalMs = Date.now() - started;
  fs.writeFileSync(out, JSON.stringify(results, null, 2));
};
