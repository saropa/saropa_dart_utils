// Orchestrator: starts a real VS Code server (code-server, whose extension host is the genuine VS Code ext host),
// installs the packaged VSIX + a runner extension, opens a browser tab so the host boots, waits for mocha results.
// Usage: node run.mjs [--untrusted] [--vsix path] ; env: HOSTTEST_CODE_SERVER, HOSTTEST_SCAN_BIN, HOSTTEST_SCRATCH
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);
const arg = (n, d) => { const i = process.argv.indexOf(n); return i < 0 ? d : (process.argv[i + 1]?.startsWith('--') || process.argv[i + 1] === undefined ? true : process.argv[i + 1]); };
const untrusted = process.argv.includes('--untrusted');
const scratch = process.env.HOSTTEST_SCRATCH || fs.mkdtempSync(path.join(os.tmpdir(), 'hosttest-'));
const serverEntry = process.env.HOSTTEST_CODE_SERVER || path.join(scratch, 'cs/node_modules/code-server/out/node/entry.js');
const scanBin = process.env.HOSTTEST_SCAN_BIN || path.join(scratch, 'bin/saropa_scan');
const vsix = arg('--vsix', path.join(scratch, 'saropa.vsix'));
const demoSrc = path.resolve(here, '../../tool/scanner/demo');
const port = process.env.HOSTTEST_PORT || (untrusted ? '8898' : '8897');
const tag = untrusted ? 'untrusted' : 'trusted';
const work = path.join(scratch, `run-${tag}`);
fs.rmSync(work, { recursive: true, force: true });
const [ud, extDir, ws, out] = ['ud', 'ext', 'ws', 'results.json'].map((n) => path.join(work, n));
fs.mkdirSync(path.join(ud, 'User'), { recursive: true });
fs.mkdirSync(extDir, { recursive: true });
fs.cpSync(demoSrc, ws, { recursive: true });
// Make the demo's saropa_dart_utils dependency an OLD hosted version so the version-sync nudge has something to say.
fs.writeFileSync(path.join(ws, 'pubspec.yaml'), fs.readFileSync(path.join(ws, 'pubspec.yaml'), 'utf8').replace(/saropa_dart_utils:\n\s+path: .*/, 'saropa_dart_utils: ^1.0.0'));
fs.writeFileSync(path.join(ws, 'pubspec.lock'), `packages:
  saropa_dart_utils:
    dependency: "direct main"
    description:
      name: saropa_dart_utils
      url: "https://pub.dev"
    source: hosted
    version: "1.0.0"
sdks:
  dart: ">=3.5.0 <4.0.0"
`);

const settings = {
  'saropaUtils.cli.path': scanBin,
  'workbench.startupEditor': 'none', 'saropaUtils.scanOnSave': false, 'saropaUtils.versionCheck.pubDev': false, 'telemetry.telemetryLevel': 'off', 'update.mode': 'none',
  'security.workspace.trust.enabled': untrusted, 'security.workspace.trust.startupPrompt': 'never', 'security.workspace.trust.banner': 'never',
  'extensions.autoUpdate': false, 'extensions.autoCheckUpdates': false, 'workbench.tips.enabled': false,
};
fs.writeFileSync(path.join(ud, 'User/settings.json'), JSON.stringify(settings, null, 2));

const cs = (...a) => spawnSync('node', [serverEntry, '--user-data-dir', ud, '--extensions-dir', extDir, ...a], { encoding: 'utf8' });
if (!fs.existsSync(vsix)) { console.error(`VSIX not found: ${vsix} (run: npx @vscode/vsce package --no-dependencies -o ${vsix})`); process.exit(2); }
console.log('install vsix:', cs('--install-extension', vsix).stdout.trim());
for (const d of ['runner-ext', 'dart-lang-ext']) {
  const manifest = JSON.parse(fs.readFileSync(path.join(here, d, 'package.json'), 'utf8'));
  const rel = `${manifest.publisher}.${manifest.name}-${manifest.version}`;
  fs.cpSync(path.join(here, d), path.join(extDir, rel), { recursive: true });
  // VS Code deletes folders it does not find in extensions.json, so register the fixture the way an install would.
  const regPath = path.join(extDir, 'extensions.json');
  const reg = JSON.parse(fs.readFileSync(regPath, 'utf8'));
  const loc = path.join(extDir, rel);
  reg.push({ identifier: { id: `${manifest.publisher}.${manifest.name}` }, version: manifest.version, relativeLocation: rel,
    location: { $mid: 1, fsPath: loc, external: `file://${loc}`, path: loc, scheme: 'file' }, metadata: { installedTimestamp: Date.now(), source: 'vsix', pinned: true } });
  fs.writeFileSync(regPath, JSON.stringify(reg));
}

// Diagnostic aid ONLY (never used for the pass/fail baseline): neutralise the activation-time TDZ crash in the production
// bundle so the rest of the scenarios can still be exercised. Bug: extension-activation.ts reads `cliLine` (declared with `let`
// AFTER `new ProgressReporter(...)`, whose constructor calls idle() -> extra()). See README "Findings".
if (process.argv.includes('--patch-tdz')) {
  const bundle = path.join(extDir, fs.readdirSync(extDir).find((n) => n.startsWith('saropa.saropa-utils-')), 'dist/extension.js');
  const src = fs.readFileSync(bundle, 'utf8');
  const patched = src.replace(/\$\{(\w+)\}`\),\1="";/, (m, v) => `\${(()=>{try{return ${v}}catch{return ""}})()}\`),${v}="";`);
  if (patched === src) { console.error('--patch-tdz: pattern not found (bundle changed?)'); process.exit(2); }
  fs.writeFileSync(bundle, patched);
  console.log('PATCHED bundle for TDZ (diagnostic run)');
}
const env = { ...process.env, HOSTTEST_OUT: out, HOSTTEST_TESTS: path.join(here, 'tests'), HOSTTEST_MOCHA: require.resolve('mocha') };
const server = spawn('node', [serverEntry, '--auth', 'none', '--bind-addr', `127.0.0.1:${port}`, '--user-data-dir', ud, '--extensions-dir', extDir,
  '--disable-telemetry', '--disable-update-check', ...(untrusted ? [] : ['--disable-workspace-trust']), ws], { env, stdio: ['ignore', fs.openSync(path.join(work, 'server.log'), 'w'), 2] });
const cleanup = () => { try { server.kill('SIGTERM'); } catch { /* gone */ } };
process.on('exit', cleanup);

// Playwright: use a globally provided one (NODE_PATH / global install); pin the browser if PLAYWRIGHT_CHROMIUM is set.
const { chromium } = require(process.env.HOSTTEST_PLAYWRIGHT || 'playwright');
const chromePath = process.env.HOSTTEST_CHROMIUM || fs.readdirSync('/opt/pw-browsers').filter((d) => /^chromium_headless_shell-/.test(d)).map((d) => path.join('/opt/pw-browsers', d, 'chrome-headless-shell-linux64/chrome-headless-shell'))[0];
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
for (let i = 0; i < 60; i++) { try { if ((await fetch(`http://127.0.0.1:${port}/healthz`)).ok) { break; } } catch { /* not yet */ } await sleep(500); }
const browser = await chromium.launch({ args: ['--no-sandbox'], executablePath: chromePath });
const page = await browser.newPage({ viewport: { width: 1400, height: 900 } });
const t0 = Date.now();
await page.goto(`http://127.0.0.1:${port}/?folder=${encodeURIComponent(ws)}`);
for (let i = 0; i < 360 && !fs.existsSync(out); i++) { await sleep(500); }
const dom = {};
if (fs.existsSync(out)) {
  await sleep(1500);
  dom.statusBar = await page.$$eval('.statusbar-item', (els) => els.map((e) => e.textContent.trim()).filter(Boolean));
  dom.notifications = await page.$$eval('.notification-toast, .notifications-list-container .notification-list-item', (els) => els.map((e) => e.textContent.trim().replace(/\s+/g, ' ')));
  dom.activityBarHasSaropa = await page.$$eval('.activitybar .action-item', (els) => els.map((e) => e.getAttribute('aria-label') || '')).then((l) => l.filter((x) => /saropa/i.test(x)));
  dom.paneHeaders = await page.$$eval('.pane-header', (els) => els.map((e) => e.textContent.trim().replace(/\s+/g, ' ')));
  const hdr = page.locator('.pane-header', { hasText: /^Saropa Utils$/ }).first();
  if (await hdr.count()) {
    if ((await hdr.getAttribute('aria-expanded')) !== 'true') { await hdr.click(); await sleep(1000); }
    dom.findingsTreeRows = await hdr.locator('xpath=..').locator('.monaco-list-row').evaluateAll((els) => els.map((e) => e.textContent.trim().replace(/\s+/g, ' ')));
  } else { dom.findingsTreeRows = 'FINDINGS VIEW NOT IN DOM'; }
  dom.tabs = await page.$$eval('.tabs-container .tab', (els) => els.map((e) => e.getAttribute('aria-label') || e.textContent.trim()));
  await page.screenshot({ path: path.join(work, `${tag}.png`) });
}
if (!fs.existsSync(out)) { await page.screenshot({ path: path.join(work, 'fail.png') }); }
await browser.close();
cleanup();
if (!fs.existsSync(out)) { console.error(`no results written after ${Math.round((Date.now() - t0) / 1000)}s; see ${work}/server.log`); process.exit(3); }
const res = JSON.parse(fs.readFileSync(out, 'utf8'));
console.log(`HOST: ${JSON.stringify(res.host)}  total ${res.totalMs} ms`);
let failed = 0;
for (const t of res.tests) { console.log(`${t.state.toUpperCase().padEnd(5)} ${t.title}${t.error ? `\n        ${t.error.split('\n').slice(0, 3).join('\n        ')}` : ''}`); if (t.state === 'fail') { failed++; } }
if (res.error) { console.log('RUNNER ERROR', res.error); failed++; }
console.log('DOM:', JSON.stringify(dom, null, 1));
console.log(`screenshot: ${path.join(work, `${tag}.png`)}`);
fs.writeFileSync(path.join(work, 'summary.json'), JSON.stringify({ res, dom }, null, 2));
process.exit(failed ? 1 : 0);
