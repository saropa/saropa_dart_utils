// One-time setup of the real VS Code server used by run.mjs. Works behind an egress allowlist that blocks
// update.code.visualstudio.com and github.com release downloads (so @vscode/test-electron cannot be used): it installs the
// npm package `code-server` (npm registry is reachable), which embeds the real VS Code workbench + extension host.
// Usage: HOSTTEST_SCRATCH=/some/dir node setup-host.mjs   (needs node 22, build tools, libkrb5-dev, ripgrep on PATH)
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
const scratch = process.env.HOSTTEST_SCRATCH; if (!scratch) { throw new Error('set HOSTTEST_SCRATCH'); }
const cs = path.join(scratch, 'cs'); fs.mkdirSync(cs, { recursive: true });
const sh = (cmd, cwd) => { const r = spawnSync('sh', ['-c', cmd], { cwd, stdio: 'inherit' }); if (r.status) { throw new Error(`failed: ${cmd}`); } };
const gyp = path.join(path.dirname(path.dirname(process.execPath)), 'lib/node_modules/npm/node_modules/node-gyp/bin/node-gyp.js');
if (!fs.existsSync(path.join(cs, 'package.json'))) { sh('npm init -y >/dev/null', cs); }
// 1. fetch code-server without running its postinstall (which downloads ripgrep from github.com: blocked).
sh('npm install code-server@4.105.1 --ignore-scripts --no-audit --no-fund', cs);   // 4.105.x targets node 22 (VS Code 1.105)
const vs = path.join(cs, 'node_modules/code-server/lib/vscode');
sh('npm install --omit=dev --ignore-scripts --no-audit --no-fund && ln -sfn node_modules node_modules.asar', vs);
sh('npm install --omit=dev --ignore-scripts --no-audit --no-fund', path.join(vs, 'extensions'));
// 2. compile only the native modules the extension host needs.
for (const m of ['node-pty', 'kerberos', '@parcel/watcher', 'native-watchdog', '@vscode/spdlog', '@vscode/deviceid']) {
  if (fs.existsSync(path.join(vs, 'node_modules', m))) { sh(`node ${gyp} rebuild`, path.join(vs, 'node_modules', m)); }
}
// 3. argon2 (password hashing for --auth password) will not build here and is unused with --auth none: stub it.
fs.writeFileSync(path.join(cs, 'node_modules/code-server/node_modules/argon2/argon2.js'), 'module.exports={hash:async()=>"x",verify:async()=>false,argon2id:2};\n');
// 4. ripgrep (workspace.findFiles needs it; the extension sets its isDartProject context via findFiles).
const rgDir = path.join(vs, 'node_modules/@vscode/ripgrep/bin'); fs.mkdirSync(rgDir, { recursive: true });
fs.rmSync(path.join(rgDir, 'rg'), { force: true }); fs.symlinkSync(spawnSync('which', ['rg'], { encoding: 'utf8' }).stdout.trim(), path.join(rgDir, 'rg'));
console.log('done; entry =', path.join(cs, 'node_modules/code-server/out/node/entry.js'));
