/** The copied diagnostics text: what it holds, and that the user's home directory never reaches the clipboard. */
import { describe, expect, it } from 'vitest';
import { DiagnosticsFacts, formatDiagnostics, redactHome } from '../core/scanner-diagnostics';
import { judgeError, judgeReport, runSelfCheck } from '../core/self-check';
import { FAILURES_KEY, MAX_FAILED_ATTEMPTS, selfCheckStore } from '../core/self-check-memory';

const win = { dir: 'C:\\Users\\jane', platform: 'win32' };
const linux = { dir: '/home/bob', platform: 'linux' };

describe('home directory redaction', () => {
  it('replaces every spelling of a Windows home', () => {
    for (const path of ['C:\\Users\\jane\\x', 'c:/users/JANE/x', 'C:\\\\Users\\\\jane\\\\x', 'file:///c%3A/Users/jane/x', '/c/Users/jane/x']) {
      const out = redactHome(path, win);
      expect(out.toLowerCase()).not.toContain('jane');
      expect(out).toContain('~');
    }
    expect(redactHome('at C:\\Users\\jane\\AppData\\x', win)).toBe('at ~\\AppData\\x');
  });
  it('replaces a POSIX home, also at the end of a sentence or in quotes', () => {
    expect(redactHome('"/home/bob/a" and /home/bob.', linux)).toBe('"~/a" and ~.');
    expect(redactHome('file:///home/bob/a', linux)).toBe('file://~/a');
  });
  it('leaves other accounts and, on Linux, other casing alone', () => {
    for (const path of ['/home/bobby/a', '/home/bob-2/a', '/home/bob.smith/a', '/home/Bob/a']) { expect(redactHome(path, linux)).toBe(path); }
  });
  it('handles regex characters in the account name', () => {
    expect(redactHome('/home/a+b (x)/f', { dir: '/home/a+b (x)', platform: 'linux' })).toBe('~/f');
  });
  it('finds a home with a space in its name inside a file URI', () => {
    expect(redactHome('file:///c%3A/Users/Jane%20Doe/x', { dir: 'C:\\Users\\Jane Doe', platform: 'win32' })).toBe('file:///~/x');
  });
  it('finds a home whose name is percent-encoded in a file URI, hex digits in either case', () => {
    const jose = { dir: 'C:\\Users\\José', platform: 'win32' };
    // The last two: the other letter case of the encoded name, and an encoded drive with encoded separators.
    for (const uri of ['file:///C:/Users/Jos%C3%A9/x', 'file:///c%3a/Users/Jos%c3%a9/x', 'file:///C:/Users/JOS%C3%89/x', 'file:///c%3A%5cUsers%5cJos%C3%a9/x']) {
      expect(redactHome(uri, jose)).toMatch(/^file:\/\/\/~(\/|%5c)x$/i);
    }
    expect(redactHome('C:\\Users\\José\\x', jose)).toBe('~\\x');
  });
  it('accepts either hex case on Linux too, without ignoring the case of the name', () => {
    const home = { dir: '/home/zoë (x)', platform: 'linux' };
    for (const uri of ['/home/zo%C3%AB%20%28x%29/f', '/home/zo%c3%ab%20(x)/f', '%2fhome%2fzo%c3%ab (x)/f']) { expect(redactHome(uri, home)).toBe('~/f'); }
    expect(redactHome('/home/zo%C3%8B%20(x)/f', home)).toBe('/home/zo%C3%8B%20(x)/f');
  });
  it('encodes a character outside the basic plane as one sequence', () => {
    expect(redactHome('/home/a%F0%9F%98%80/f', { dir: '/home/a\u{1F600}', platform: 'linux' })).toBe('~/f');
  });
  it('changes nothing when the home is empty or a root', () => {
    for (const dir of ['', '/', 'C:\\']) { expect(redactHome('C:\\x /y', { dir, platform: 'win32' })).toBe('C:\\x /y'); }
  });
});

describe('diagnostics text', () => {
  const facts: DiagnosticsFacts = { extensionVersion: '2.1.2', os: 'linux 6.1 x64', scannerSource: 'built: built from source (/home/bob/s)',
    scannerVersion: '0.3.0', doctor: 'root /home/bob/p' };

  it('lists the facts and redacts all of them', () => {
    const out = formatDiagnostics({ ...facts, warning: 'cannot run', failure: 'spawn /home/bob/s EACCES' }, linux);
    expect(out).toBe(['Saropa Utils scanner diagnostics', 'extension version: 2.1.2', 'os: linux 6.1 x64', 'scanner source: built: built from source (~/s)',
      'scanner version: 0.3.0', 'warning:', 'cannot run', 'reported failure:', 'spawn ~/s EACCES', 'doctor:', 'root ~/p'].join('\n'));
  });
  it('omits headings with nothing under them', () => {
    expect(formatDiagnostics(facts, linux)).not.toMatch(/warning:|reported failure:/);
  });
  it('redacts before clipping, so a cut never leaves part of the home path', () => {
    // Positioned so that clipping the raw text would end in the middle of "/home/bob".
    const out = formatDiagnostics({ ...facts, doctor: `${'x'.repeat(19_994)} /home/bob/p ${'y'.repeat(100)}` }, linux);
    expect(out).toContain('(truncated)');
    expect(out).not.toContain('/home');
  });
});

describe('long self-check failures', () => {
  // Positioned so that a 2000-character cut would end in the middle of "/home/bob".
  const long = `${'x'.repeat(1994)} /home/bob/p ${'y'.repeat(100)}`;

  it('keeps the detail whole until it is redacted', () => {
    for (const detail of [judgeError(new Error(long)).detail, judgeReport(long).detail]) {
      expect(detail).toContain(long);
      const out = formatDiagnostics({ extensionVersion: '1', os: 'o', scannerSource: 's', scannerVersion: 'v', doctor: 'd', failure: detail }, linux);
      expect(out).toContain('~/p');
      expect(out).not.toContain('/home');
    }
  });
  it('shortens only the log copy, and hands the warning the whole text', async () => {
    const state = new Map<string, unknown>([[FAILURES_KEY, { version: '1', count: MAX_FAILED_ATTEMPTS - 1, at: 0 }]]);
    const memento = { get: <T>(k: string): T | undefined => state.get(k) as T | undefined, update: async (k: string, v: unknown) => { state.set(k, v); } };
    const logs: string[] = []; const warned: string[] = [];
    const fail = async (): Promise<string> => { throw new Error(long); };
    await runSelfCheck({ version: '1', store: selfCheckStore(memento, '1', { now: () => Date.now(), lock: { acquire: () => true, release: () => undefined } }),
      blocker: () => undefined, scannerReady: () => Promise.resolve(), doctor: fail, versionProbe: fail,
      alreadyWarned: () => false, warn: (d) => warned.push(d), log: (l) => logs.push(l) });
    expect(warned).toEqual([long]);
    expect(logs[0]).not.toContain('y');
    expect(logs[0].length).toBeLessThan(2100);
  });
});
