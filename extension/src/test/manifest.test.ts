import { readFileSync } from 'node:fs';
import * as path from 'node:path';
import { describe, expect, it } from 'vitest';
import { DEEP_LINKS, EXTENSION_ID, findingId } from '../core/ids';

const root = path.join(__dirname, '../..');
const pkg = JSON.parse(readFileSync(path.join(root, 'package.json'), 'utf8'));
const nls = JSON.parse(readFileSync(path.join(root, 'package.nls.json'), 'utf8'));
const commands: string[] = pkg.contributes.commands.map((c: { command: string }) => c.command);

describe('manifest', () => {
  it('follows the saropa.saropa-<tool> id pattern', () => {
    expect(`${pkg.publisher}.${pkg.name}`).toBe(EXTENSION_ID);
    expect(pkg.name).toMatch(/^saropa-[a-z-]+$/);
  });
  it('keeps one consistent saropaScanner. prefix for commands and settings', () => {
    for (const c of commands) { expect(c.startsWith('saropaScanner.')).toBe(true); }
    for (const k of Object.keys(pkg.contributes.configuration.properties)) { expect(k.startsWith('saropaScanner.')).toBe(true); }
  });
  it('has no dedicated container and exactly one view, in the Explorer', () => {
    expect(pkg.contributes.viewsContainers).toBeUndefined();
    expect(Object.keys(pkg.contributes.views)).toEqual(['explorer']);
    expect(pkg.contributes.views.explorer.map((v: { id: string }) => v.id)).toEqual(['saropaScanner.findings']);
  });
  it('has no Execution screen and a frozen Config screen (only Open Settings remains)', () => {
    expect(commands).not.toContain('saropaScanner.openExecution');
    expect(commands).not.toContain('saropaScanner.openConfig');
    expect(commands).toEqual(expect.arrayContaining(['saropaScanner.openSettings', 'saropaScanner.excludeList', 'saropaScanner.excludeAdd', 'saropaScanner.openReport']));
  });
  it('every menu entry and deep link refers to a contributed command', () => {
    const menus = Object.values(pkg.contributes.menus).flat() as { command: string }[];
    for (const m of menus) { expect(commands).toContain(m.command); }
    for (const id of Object.values(DEEP_LINKS)) { expect(commands).toContain(id); }
  });
  it('every command title resolves in the nls bundle', () => {
    for (const c of pkg.contributes.commands as { title: string }[]) { expect(nls[c.title.slice(1, -1)]).toBeTruthy(); }
  });
});

describe('findingId', () => {
  it('is stable and position specific', () => {
    const r = { startLine: 3, startCol: 5, endLine: 3, endCol: 9 };
    expect(findingId({ ruleId: 'x', file: 'lib/a.dart', range: r })).toBe('x|lib/a.dart|3:5');
  });
});
