/** Bundles src/extension.ts -> dist/extension.js (cjs, node, vscode external). */
const esbuild = require('esbuild');

const production = process.argv.includes('--production');
const watch = process.argv.includes('--watch');

async function main() {
  const ctx = await esbuild.context({
    entryPoints: ['src/extension.ts'], bundle: true, format: 'cjs', platform: 'node', outfile: 'dist/extension.js',
    external: ['vscode'], minify: production, sourcemap: !production, logLevel: 'info',
  });
  if (watch) { await ctx.watch(); } else { await ctx.rebuild(); await ctx.dispose(); }
}
main().catch((e) => { console.error(e); process.exit(1); });
