import { readFileSync } from 'node:fs';
import * as path from 'node:path';
import { describe, expect, it } from 'vitest';
import { DEEP_LINKS, DEFAULT_SCAN_COMMAND, EXTENSION_ID, findingId } from '../core/ids';

const root = path.join(__dirname, '../..');
const pkg = JSON.parse(readFileSync(path.join(root, 'package.json'), 'utf8'));
const nls = JSON.parse(readFileSync(path.join(root, 'package.nls.json'), 'utf8'));
const commands: string[] = pkg.contributes.commands.map((c: { command: string }) => c.command);

describe('manifest', () => {
  // The extension ships in the same repo as the Dart package and is versioned in lockstep with it,
  // so a bump in pubspec.yaml without a matching package.json bump (or vice versa) fails here.
  it('has the same version as the saropa_dart_utils package (pubspec.yaml)', () => {
    const pubspec = readFileSync(path.join(root, '../pubspec.yaml'), 'utf8');
    const match = /^version:\s*(\S+)\s*$/m.exec(pubspec);
    expect(match?.[1]).toBeDefined();
    expect(pkg.version).toBe(match?.[1]);
  });
  it('contributes the same default scan command the code falls back to', () => {
    expect(pkg.contributes.configuration.properties['saropaUtils.command'].default).toBe(DEFAULT_SCAN_COMMAND);
  });
  it('follows the saropa.saropa-<tool> id pattern', () => {
    expect(`${pkg.publisher}.${pkg.name}`).toBe(EXTENSION_ID);
    expect(pkg.name).toMatch(/^saropa-[a-z-]+$/);
  });
  it('keeps one consistent saropaUtils. prefix for commands and settings', () => {
    for (const c of commands) { expect(c.startsWith('saropaUtils.')).toBe(true); }
    for (const k of Object.keys(pkg.contributes.configuration.properties)) { expect(k.startsWith('saropaUtils.')).toBe(true); }
  });
  // Pins the structure from the move out of Explorer: a dedicated Activity Bar container holding the one findings view.
  it('has its own saropaUtils Activity Bar container holding exactly the findings view', () => {
    const containers: { id: string }[] = pkg.contributes.viewsContainers.activitybar;
    expect(containers.map((c) => c.id)).toEqual(['saropaUtils']);
    expect(Object.keys(pkg.contributes.views)).toEqual(['saropaUtils']);
    expect(pkg.contributes.views.saropaUtils.map((v: { id: string }) => v.id)).toEqual(['saropaUtils.findings']);
  });
  // setupScanner re-runs scanner setup; it must be user-reachable (declared, titled via nls, in the view overflow menu).
  it('declares saropaUtils.setupScanner with an nls title and an overflow menu entry', () => {
    const cmd = pkg.contributes.commands.find((c: { command: string }) => c.command === 'saropaUtils.setupScanner');
    expect(cmd).toBeDefined();
    expect(nls[cmd.title.slice(1, -1)]).toBeTruthy();
    const entry = pkg.contributes.menus['view/title'].find((m: { command: string }) => m.command === 'saropaUtils.setupScanner');
    expect(entry).toMatchObject({ when: 'view == saropaUtils.findings', group: 'overflow@5' });
  });
  it('has no Execution screen and a frozen Config screen (only Open Settings remains)', () => {
    expect(commands).not.toContain('saropaUtils.openExecution');
    expect(commands).not.toContain('saropaUtils.openConfig');
    expect(commands).toEqual(expect.arrayContaining(['saropaUtils.openSettings', 'saropaUtils.excludeList', 'saropaUtils.excludeAdd', 'saropaUtils.openReport']));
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
