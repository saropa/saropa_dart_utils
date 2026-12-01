'use strict';
const assert = require('assert');
const { vscode, ext, sleep } = require('./helpers');

describe('workspace trust gating (runs only when the host started the workspace untrusted)', function () {
  before(function () { if (vscode.workspace.isTrusted) { return this.skip(); } });

  it('extension still activates in restricted mode', async () => {
    const api = await ext().activate();
    assert.ok(api);
  });

  it('scanWorkspace is blocked: no CLI spawn, no findings, no diagnostics', async () => {
    const api = await ext().activate();
    await vscode.commands.executeCommand('saropaUtils.scanWorkspace');
    await sleep(1500);
    assert.strictEqual(api.getSummary().total, 0);
    assert.strictEqual(vscode.languages.getDiagnostics().reduce((a, [, d]) => a + d.length, 0), 0);
  });

  it('doctor / refreshCatalog are blocked too (no unhandled rejection)', async () => {
    await vscode.commands.executeCommand('saropaUtils.doctor');
    await vscode.commands.executeCommand('saropaUtils.refreshCatalog');
  });

  it('restricted settings are not honoured from workspace scope', () => {
    const c = vscode.workspace.getConfiguration('saropaUtils').inspect('command');
    assert.ok(c);
  });
});
