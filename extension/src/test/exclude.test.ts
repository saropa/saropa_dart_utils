import { describe, expect, it } from 'vitest';
import { countMatches, globForPath, globToRegExp, matchesAny, matchesGlob, validateGlob } from '../exclude/exclude-glob';
import { ExcludeService } from '../exclude/exclude-service';
import { ScannerClient } from '../core/types';

describe('validateGlob', () => {
  it.each(['lib/gen/**', '**/*.g.dart', 'test/{a,b}/*.dart', 'a/[bc].dart', 'lib/a.dart'])('accepts %s', (g) => {
    expect(validateGlob(g).ok).toBe(true);
  });
  it.each([
    ['', 'empty'], ['   ', 'empty'], ['/abs/path', 'absolute'], ['C:/x', 'absolute'], ['a\\b', 'forward'],
    ['../up/**', '..'], ['**', 'every'], ['**/*', 'every'], ['*', 'every'], ['a/{b,c', 'braces'], ['a/[b', 'brackets'],
    ['a\nb', 'single line'], ['x'.repeat(300), 'longer'],
  ])('rejects %j', (g, why) => {
    const r = validateGlob(g);
    expect(r.ok).toBe(false);
    expect(r.error?.toLowerCase()).toContain(why.toLowerCase());
  });
});

describe('glob matching', () => {
  it('handles **, *, ?, braces', () => {
    expect(matchesGlob('lib/gen/**', 'lib/gen/a/b.dart')).toBe(true);
    expect(matchesGlob('lib/gen/**', 'lib/other/b.dart')).toBe(false);
    expect(matchesGlob('**/*.g.dart', 'lib/x/a.g.dart')).toBe(true);
    expect(matchesGlob('**/*.g.dart', 'a.g.dart')).toBe(true);
    expect(matchesGlob('lib/*.dart', 'lib/a/b.dart')).toBe(false);
    expect(matchesGlob('a?.dart', 'ab.dart')).toBe(true);
    expect(matchesGlob('t/{a,b}/*.dart', 't/b/x.dart')).toBe(true);
    expect(matchesGlob('t/{a,b}/*.dart', 't/c/x.dart')).toBe(false);
  });
  it('treats a plain directory path as its contents and escapes regex chars', () => {
    expect(matchesGlob('lib/gen', 'lib/gen/a.dart')).toBe(true);
    expect(globToRegExp('a.b').test('axb')).toBe(false);
    expect(matchesGlob('lib\\a.dart'.replace('\\', '/'), 'lib/a.dart')).toBe(true);
  });
  it('counts matches and ignores invalid globs', () => {
    const files = ['lib/a.dart', 'lib/gen/b.dart', 'lib/gen/c.dart', 'test/a_test.dart'];
    expect(countMatches('lib/gen/**', files)).toBe(2);
    expect(countMatches('**/*_test.dart', files)).toBe(1);
    expect(countMatches('**', files)).toBe(0);
    expect(matchesAny(['x/**', 'lib/gen/**'], 'lib/gen/b.dart')).toBe(true);
  });
  it('builds globs from explorer paths', () => {
    expect(globForPath('lib/gen', true)).toBe('lib/gen/**');
    expect(globForPath('lib\\gen\\', true)).toBe('lib/gen/**');
    expect(globForPath('./lib/a.dart', false)).toBe('lib/a.dart');
  });
});

function svc(failCli = false): { s: ExcludeService; list: () => string[]; calls: string[] } {
  let list = ['**/build/**'];
  const calls: string[] = [];
  const client = {
    excludeAdd: async (_r: string, g: string) => { calls.push(`add ${g}`); if (failCli) { throw new Error('no CLI'); } },
    excludeRemove: async (_r: string, g: string) => { calls.push(`rm ${g}`); },
  } as unknown as ScannerClient;
  return { s: new ExcludeService({ get: () => list, set: async (l) => { list = l; }, client, root: () => '/w' }), list: () => list, calls };
}

describe('ExcludeService', () => {
  it('adds, dedupes, validates, removes', async () => {
    const { s, list, calls } = svc();
    expect(await s.add('lib/gen/**')).toEqual({ ok: true });
    expect(list()).toEqual(['**/build/**', 'lib/gen/**']);
    expect((await s.add('lib/gen/**')).error).toMatch(/Already/);
    expect((await s.add('/abs')).ok).toBe(false);
    expect((await s.remove('nope')).ok).toBe(false);
    expect((await s.remove('lib/gen/**')).ok).toBe(true);
    expect(list()).toEqual(['**/build/**']);
    expect(calls).toEqual(['add lib/gen/**', 'rm lib/gen/**']);
  });
  it('keeps the setting when the CLI yaml edit fails', async () => {
    const { s, list } = svc(true);
    const r = await s.add('x/**');
    expect(r.ok).toBe(true); expect(r.warning).toMatch(/not updated/);
    expect(list()).toContain('x/**');
  });
});

describe('case-insensitive matching', () => {
  it('folds case when asked and stays exact otherwise', () => {
    expect(matchesGlob('Lib/Gen/**', 'lib/gen/a.dart', true)).toBe(true);
    expect(matchesGlob('Lib/Gen/**', 'lib/gen/a.dart', false)).toBe(false);
    expect(matchesAny(['**/*.G.DART'], 'x/a.g.dart', true)).toBe(true);
    expect(countMatches('LIB/**', ['lib/a.dart', 'Lib/b.dart', 'other/c.dart'], true)).toBe(2);
    expect(countMatches('LIB/**', ['lib/a.dart', 'Lib/b.dart'], false)).toBe(0);
  });
});
