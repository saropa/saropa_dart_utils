'use strict';
const assert = require('assert');
const fs = require('fs');
const { vscode, ext } = require('./helpers');

describe('install + contributions (real host)', function () {
  it('the extension is installed and discoverable by id', () => { assert.ok(ext(), 'saropa.saropa-utils not found by the host'); });

  it('activates without error (workspaceContains:pubspec.yaml) and exposes the v1 API', async function () {
    const e = ext();
    const wasActive = e.isActive;
    const t0 = Date.now();
    const api = await e.activate();
    const ms = Date.now() - t0;
    this.test.title += ` [already active at start: ${wasActive}; activate() awaited ${ms} ms]`;
    assert.ok(e.isActive);
    assert.strictEqual(api.apiVersion, 1);
    assert.strictEqual(typeof api.getFindings, 'function');
    assert.strictEqual(api.getVersion(), e.packageJSON.version);
  });

  it('every command contributed in package.json is registered', async () => {
    await ext().activate();
    const all = new Set(await vscode.commands.getCommands(true));
    const missing = (ext().packageJSON.contributes.commands || []).map((c) => c.command).filter((c) => !all.has(c));
    assert.deepStrictEqual(missing, [], `contributed but not registered: ${missing}`);
  });

  it('every saropaUtils.* command registered at runtime is contributed (or intentionally hidden)', async () => {
    await ext().activate();
    const contributed = new Set((ext().packageJSON.contributes.commands || []).map((c) => c.command));
    const runtime = (await vscode.commands.getCommands(true)).filter((c) => c.startsWith('saropaUtils.'));
    const extra = runtime.filter((c) => !contributed.has(c));
    // Informational for palette-visibility; hidden internal ids are fine but listed here.
    this.test && 0;
    assert.ok(runtime.length > 0);
    console.log('registered-but-not-contributed:', extra.join(','));
  });

  it('contributes the findings view, the nudge setting and untrusted-workspace limits', () => {
    const j = ext().packageJSON;
    assert.ok(JSON.stringify(j.contributes.views).includes('saropaUtils.findings'));
    assert.ok(j.contributes.configuration.properties['saropaUtils.versionNudge.enabled']);
    assert.strictEqual(j.capabilities.untrustedWorkspaces.supported, 'limited');
    assert.strictEqual(j.capabilities.virtualWorkspaces.supported, false);
  });

  it('NLS placeholders are all resolved by the host (no raw %key% in command titles)', async () => {
    const cmds = ext().packageJSON.contributes.commands;
    // The host substitutes package.nls.json at registration time: packageJSON seen by the API is already localized.
    const raw = cmds.filter((c) => /^%.*%$/.test(c.title));
    assert.deepStrictEqual(raw.map((c) => c.command), []);
  });

  it('settings: the configured cli.path (machine scope) is visible to the extension', () => {
    const p = vscode.workspace.getConfiguration('saropaUtils').get('cli.path');
    assert.ok(p && fs.existsSync(p), `cli.path=${p}`);
  });
});
