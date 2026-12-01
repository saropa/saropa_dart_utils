/** Fails when package.json %keys% and package.nls.json disagree. */
import { readFileSync } from 'node:fs';

const pkg = readFileSync('package.json', 'utf8');
const nls = JSON.parse(readFileSync('package.nls.json', 'utf8'));
const used = new Set([...pkg.matchAll(/"%([^%"]+)%"/g)].map((m) => m[1]));
const missing = [...used].filter((k) => !(k in nls));
const unused = Object.keys(nls).filter((k) => !used.has(k));
if (missing.length || unused.length) {
  if (missing.length) { console.error('Missing in package.nls.json:', missing.join(', ')); }
  if (unused.length) { console.error('Unused in package.nls.json:', unused.join(', ')); }
  process.exit(1);
}
console.log(`verify-nls: ${used.size} keys OK`);
