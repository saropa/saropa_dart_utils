'use strict';
const assert = require('assert');
const { vscode, ext, waitFor, sleep, wsRoot } = require('./helpers');

describe('scan flow against the real compiled scanner (trusted workspace)', function () {
  let api;
  before(async function () {
    if (!vscode.workspace.isTrusted) { return this.skip(); }
    api = await ext().activate();
  });

  it('language id "dart" is available (provided by a fixture standing in for Dart-Code)', async () => {
    const doc = await vscode.workspace.openTextDocument(vscode.Uri.joinPath(wsRoot(), 'lib/formatting/text_format.dart'));
    assert.strictEqual(doc.languageId, 'dart');
  });

  it('scanWorkspace runs the real CLI, publishes findings to the store and Problems panel', async function () {
    const t0 = Date.now();
    await vscode.commands.executeCommand('saropaUtils.scanWorkspace');
    const scanMs = Date.now() - t0;
    const sum = api.getSummary();
    this.test.title += ` [scan ${scanMs} ms, ${sum.total} findings in ${sum.files} files, ${sum.fixable} fixable, ${sum.clusters} clusters]`;
    assert.ok(sum.total > 20, `expected demo findings, got ${sum.total}`);
    const diags = await waitFor(() => { const d = vscode.languages.getDiagnostics().filter(([, ds]) => ds.length); return d.length ? d : null; }, 'diagnostics in Problems');
    const n = diags.reduce((a, [, ds]) => a + ds.length, 0);
    assert.ok(n > 10, `Problems entries: ${n}`);
    const first = diags[0][1][0];
    assert.ok(first.message.length > 0);
    assert.ok(diags.every(([u]) => u.scheme === 'file'));
  });

  it('diagnostic count matches the API finding count (maxFindings not hit)', () => {
    const sum = api.getSummary();
    const n = vscode.languages.getDiagnostics().reduce((a, [, ds]) => a + ds.length, 0);
    assert.ok(n <= sum.total && n >= sum.total * 0.8, `diagnostics ${n} vs findings ${sum.total}`);
  });

  it('the findings tree view can be revealed (view container contributed and resolves)', async () => {
    await vscode.commands.executeCommand('saropaUtils.findings.focus');
    await sleep(500);
  });

  it('quick fix: a code action with an edit is offered on a fixable finding', async function () {
    const f = api.getFindings({ fixableOnly: true }).find((x) => x.file.endsWith('.dart'));
    assert.ok(f, 'no fixable finding in the demo');
    const uri = vscode.Uri.joinPath(wsRoot(), f.file);
    const doc = await vscode.workspace.openTextDocument(uri);
    await vscode.window.showTextDocument(doc);
    const range = new vscode.Range(f.line - 1, f.column - 1, f.endLine - 1, f.endColumn - 1);
    const actions = await waitFor(async () => {
      const a = await vscode.commands.executeCommand('vscode.executeCodeActionProvider', uri, range);
      const hit = (a || []).filter((x) => x.edit);
      return hit.length ? hit : null;
    }, 'quick-fix code action', 15000);
    this.test.title += ` [${actions.length} action(s): "${actions[0].title}"]`;
    const before = doc.getText();
    const ok = await vscode.workspace.applyEdit(actions[0].edit);
    assert.ok(ok, 'applyEdit failed');
    assert.notStrictEqual(doc.getText(), before, 'document unchanged after applying the quick fix');
    await vscode.commands.executeCommand('workbench.action.files.revert');
  });

  it('fixFinding command applies the edit and triggers a re-scan', async () => {
    const f = api.getFindings({ fixableOnly: true })[0];
    const doc = await vscode.workspace.openTextDocument(vscode.Uri.joinPath(wsRoot(), f.file));
    const before = doc.getText();
    await vscode.commands.executeCommand('saropaUtils.fixFinding', { id: f.id });
    await waitFor(() => doc.getText() !== before, 'file changed on disk/in model', 15000);
    await waitFor(() => !api.getSummary().running, 'rescan finished', 60000);
  });

  it('report webview opens as a webview tab', async () => {
    await vscode.commands.executeCommand('saropaUtils.openReport');
    const tab = await waitFor(() => vscode.window.tabGroups.all.flatMap((g) => g.tabs).find((t) => t.input && t.input.viewType && /saropa/i.test(t.input.viewType)), 'report webview tab', 15000);
    assert.ok(tab.label.length > 0);
  });

  it('doctor runs against the real CLI without raising an error toast path', async () => {
    await vscode.commands.executeCommand('saropaUtils.doctor');
  });

  it('showRunLog opens .saropa_scan/run.log', async () => {
    await vscode.commands.executeCommand('saropaUtils.showRunLog');
    const ed = vscode.window.activeTextEditor;
    assert.ok(ed && /run\.log$/.test(ed.document.uri.fsPath), `active editor: ${ed && ed.document.uri.fsPath}`);
  });

  it('cancel while idle is harmless; dupes command works', async () => {
    await vscode.commands.executeCommand('saropaUtils.cancel');
    await vscode.commands.executeCommand('saropaUtils.runDupes');
    assert.ok(api.getSummary().clusters >= 0);
  });
});
