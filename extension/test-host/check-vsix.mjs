// Packaging audit: node check-vsix.mjs <file.vsix>. Fails on leaked sources/maps/node_modules/tests, missing runtime files.
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
const f = process.argv[2];
const list = execFileSync('unzip', ['-Z1', f], { encoding: 'utf8' }).split('\n').filter(Boolean).filter((n) => n.startsWith('extension/'));
const bad = list.filter((n) => /(^|\/)(src|scripts|test|tests|test-host|test-platform|node_modules)\//.test(n) || /\.(ts|map|mts)$/.test(n) || /\.gitignore$|eslint|tsconfig|vitest/.test(n));
const need = ['extension/package.json', 'extension/package.nls.json', 'extension/dist/extension.js'];
const missing = need.filter((n) => !list.includes(n));
const optional = ['extension/LICENSE.txt', 'extension/LICENSE', 'extension/readme.md', 'extension/changelog.md'].filter((n) => !list.some((x) => x.toLowerCase() === n.toLowerCase()));
console.log(`${list.length} files, ${(fs.statSync(f).size / 1024).toFixed(1)} KB`);
console.log(list.join('\n'));
if (bad.length) { console.log(`LEAKED (should be excluded by .vscodeignore): ${bad.join(', ')}`); }
if (missing.length) { console.log(`MISSING: ${missing.join(', ')}`); }
if (optional.length) { console.log(`note: not present: ${optional.join(', ')}`); }
process.exit(bad.length || missing.length ? 1 : 0);
