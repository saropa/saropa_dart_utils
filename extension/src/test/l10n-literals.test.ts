/** Static string extraction only sees literals, so every `l10n.t` call must be given its text inline. */
import * as fs from 'node:fs';
import * as path from 'node:path';
import { describe, expect, it } from 'vitest';
import ts from 'typescript';

const src = path.join(__dirname, '..');

/** Non-test TypeScript sources under `dir`. */
function sources(dir: string): string[] {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((e) => {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) { return e.name === 'test' ? [] : sources(p); }
    return p.endsWith('.ts') ? [p] : [];
  });
}

/** `file:line` of every `l10n.t(...)` call under `node` whose first argument is not a string literal. */
function nonLiteralCalls(file: ts.SourceFile, node: ts.Node = file): string[] {
  const found: string[] = [];
  if (ts.isCallExpression(node) && /(^|\.)l10n\.t$/.test(node.expression.getText(file))) {
    const first = node.arguments[0];
    if (!first || !ts.isStringLiteralLike(first)) { found.push(`${file.fileName}:${file.getLineAndCharacterOfPosition(node.pos).line + 1}`); }
  }
  node.forEachChild((c) => { found.push(...nonLiteralCalls(file, c)); });
  return found;
}

describe('localizable strings', () => {
  it('passes every l10n.t message as a literal', () => {
    const bad = sources(src).flatMap((f) => nonLiteralCalls(ts.createSourceFile(f, fs.readFileSync(f, 'utf8'), ts.ScriptTarget.ES2022, true)));
    expect(bad).toEqual([]);
  });
});
