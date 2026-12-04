/** What redaction hides beyond the plain home path: account names, other spellings of the home, and recognizable secrets. */
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { describe, expect, it, vi } from 'vitest';
import { userIdentity } from '../cli/user-identity';
import { Home, redactHome, shortNamePattern } from '../core/redact-paths';
import { redactSecrets } from '../core/redact-secrets';
import { redactUsers } from '../core/redact-user';
import { redact } from '../core/scanner-diagnostics';

const who = vi.hoisted(() => ({ home: '', record: '', name: '' }));
// Empty values fall through to the real machine.
vi.mock('os', async (orig) => {
  const real = await orig<typeof import('os')>();
  return { ...real, homedir: () => who.home || real.homedir(),
    userInfo: () => { if (who.name === 'throw') { throw new Error('no passwd entry'); } return { ...real.userInfo(), ...(who.name ? { username: who.name, homedir: who.record } : {}) }; } };
});

const linux = (user: string, over: Partial<Home> = {}): Home => ({ dir: `/home/${user}`, platform: 'linux', users: [user], ...over });
const win = (folder: string, over: Partial<Home> = {}): Home => ({ dir: `C:\\Users\\${folder}`, platform: 'win32', users: [folder], ...over });

describe('account name redaction', () => {
  it('replaces the bare name as a path segment and as a word', () => {
    expect(redactUsers('/mnt/jane/x owner jane, jane@host JANE', linux('jane'))).toBe('/mnt/<user>/x owner <user>, <user>@host JANE');
    expect(redactUsers('D:\\work\\JANE\\x and file%3A%2F%2Fsrv%2Fjane%2Fx', win('jane'))).toBe('D:\\work\\<user>\\x and file%3A%2F%2Fsrv%2F<user>%2Fx');
  });
  it('leaves longer names and dotted names alone', () => {
    const text = 'janet /srv/jane-2 jane_utils jane.yaml sjane';
    expect(redactUsers(text, linux('jane'))).toBe(text);
  });
  it('replaces a three-letter name only as a path segment', () => {
    expect(redactUsers('/srv/bob/x said bob', linux('bob'))).toBe('/srv/<user>/x said bob');
  });
  it('never replaces a very short or ordinary account name', () => {
    for (const name of ['al', 'root', 'Admin', 'user', 'runner', 'saropa', 'scanner']) {
      const text = `/srv/${name}/x ${name}`;
      expect(redactUsers(text, linux(name))).toBe(text);
    }
  });
  it('matches composed and decomposed forms of the name', () => {
    const composed = 'zo\u00eb'.normalize('NFC'); const decomposed = composed.normalize('NFD');
    for (const [known, seen] of [[composed, decomposed], [decomposed, composed]]) {
      expect(redactUsers(`/srv/${seen}/x`, linux(known))).toBe('/srv/<user>/x');
      expect(redactHome(`/home/${seen}/x`, linux(known))).toBe('~/x');
      expect(redactHome(`file:///home/${encodeURIComponent(seen)}/x`, linux(known))).toBe('file://~/x');
    }
  });
  it('does not take a decomposed accent for the end of a shorter name', () => {
    const other = '/home/jose\u0301/x';
    expect(redact(other, linux('jose'))).toBe(other);
  });
});

describe('other spellings of the home', () => {
  it('replaces a link target that contains the plain home, whole', () => {
    const home = linux('jane', { aliases: ['/data/home/jane'] });
    expect(redactHome('/data/home/jane/a /home/jane/b', home)).toBe('~/a ~/b');
  });
  it('derives Windows short names', () => {
    expect(redactHome('C:\\Users\\JANEDO~1\\AppData', win('Jane Doe'))).toBe('~\\AppData');
    expect(redactHome('c:/users/christ~2/x', win('christopher'))).toBe('~/x');
    expect(redactHome('C:\\Users\\JA3F2A~1\\x', win('Jane Doe'))).toBe('~\\x');
    expect(redactHome('C:\\Users\\JOHN~1.SMI\\x', win('john.smith'))).toBe('~\\x');
    expect(redactUsers('E:\\profiles\\CHRIST~1\\x', win('christopher'))).toBe('E:\\profiles\\<user>\\x');
  });
  it('derives no short name where none is needed or knowable, or outside Windows', () => {
    expect(shortNamePattern('jane')).toBeUndefined();
    expect(shortNamePattern('\u00e9\u00e9 \u00e9')).toBeUndefined();
    expect(redactHome('/home/CHRIST~1/x', linux('christopher'))).toBe('/home/CHRIST~1/x');
  });
});

describe('boundary before the home', () => {
  const root = linux('rootless', { dir: '/root' });
  it('leaves a home spelled inside a longer path alone', () => {
    const text = '/srv/app/root/lib ./root/x ~/root/x file:///srv/app/root/lib file%3A%2F%2F%2Fsrv%2Fapp%2Froot';
    expect(redactHome(text, root)).toBe(text);
    expect(redactHome('/mnt/c/Users/jane/x', win('jane'))).toBe('/mnt/c/Users/jane/x');
    expect(redactHome('D:\\copy\\home\\jane', linux('jane'))).toBe('D:\\copy\\home\\jane');
  });
  const cases: [string, string][] = [
    ['/root/x', '~/x'], ['at /root.', 'at ~.'], ['dir="/root"', 'dir="~"'], ['HOME=/root', 'HOME=~'], ['PATH=/bin:/root/bin', 'PATH=/bin:~/bin'],
    ['(file:///root/a.dart:3)', '(file://~/a.dart:3)'], ['file://localhost/root/a', 'file://localhost~/a'],
    ['file%3A%2F%2F%2Froot%2Fa', 'file%3A%2F%2F~%2Fa'], ['open%20%2Froot', 'open%20~'],
    ['{"e":"at\\n/root/x"}', '{"e":"at\\n~/x"}'], ['\u001b[31m/root/x', '\u001b[31m~/x'],
  ];
  for (const [input, expected] of cases) {
    it(`still hides the home in ${JSON.stringify(input)}`, () => { expect(redactHome(input, root)).toBe(expected); });
  }
});

describe('secret redaction', () => {
  const cases: [string, string][] = [
    ['https://jane:p@ss@example.com/x', 'https://<redacted>@example.com/x'],
    ['git fetch https://ghp_abcdefghijklmnopqrstuv@github.com/a', 'git fetch https://<redacted>@github.com/a'],
    ['token ghp_abcdefghijklmnopqrstuvwxyz012345 refused', 'token <redacted> refused'],
    ['key AKIAIOSFODNN7EXAMPLE', 'key <redacted>'],
    ['jwt eyJhbGciOi.eyJzdWIiOi.SflKxwRJSMeK', 'jwt <redacted>'],
    ['Authorization: Bearer abc.def-123', 'Authorization: <redacted>'],
    ['sent Bearer abcdef1234567890', 'sent Bearer <redacted>'],
    ['PUB_TOKEN=abc123 next', 'PUB_TOKEN=<redacted> next'],
    ['?access_token=abc123&page=2', '?access_token=<redacted>&page=2'],
    ['password: hunter2', 'password: <redacted>'],
    ['{"client_secret": "a b c", "n": 1}', '{"client_secret": "<redacted>", "n": 1}'],
    ["Server=x;Pwd=hunter2;", 'Server=x;Pwd=<redacted>;'],
    ['run --password hunter2 now', 'run --password <redacted> now'],
    ['run --password "hunter two" now', 'run --password "<redacted>" now'],
    ["run --token 'abc def' --page 2", "run --token '<redacted>' --page 2"],
    ['--secret "a \\"b\\" c" end', '--secret "<redacted>" end'],
    ['--api-key "-starts-with-dash"', '--api-key "<redacted>"'],
    ['cut --access-token "abc def', 'cut --access-token "<redacted>'],
    ["cut --passwd 'abc def\nnext", "cut --passwd '<redacted>\nnext"],
    ['-----BEGIN RSA PRIVATE KEY-----\nMIIE\n-----END RSA PRIVATE KEY-----\nafter', '<redacted>\nafter'],
    ['cut -----BEGIN PRIVATE KEY-----\nMIIE', 'cut <redacted>'],
  ];
  for (const [input, expected] of cases) {
    it(`hides the secret in ${JSON.stringify(input.slice(0, 30))}`, () => {
      expect(redactSecrets(input)).toBe(expected);
      // The formatter redacts sections and then the whole text.
      expect(redactSecrets(expected)).toBe(expected);
    });
  }
  it('leaves ordinary tool output alone', () => {
    for (const text of ['Unexpected token: ;', 'PWD=/srv/app', 'max_tokens=100', 'credential.helper=manager', 'if (password == null)',
      'bearer authentication failed', 'https://example.com/a?mail=x@y.z', 'package:saropa_dart_utils/a.dart', 'task-runner-for-everything-here']) {
      expect(redactSecrets(text)).toBe(text);
    }
  });
  it('runs after the home path, so a value never takes half of a home with a space', () => {
    expect(redact('secret_file_token=/home/Jane Doe/key', linux('Jane Doe'))).toBe('secret_file_token=<redacted>');
    expect(redact('token=x /home/Jane Doe/key', linux('Jane Doe'))).toBe('token=<redacted> ~/key');
  });
});

describe('identity read from this machine', () => {
  it('adds the account record, the folder names and where a linked home points', () => {
    const base = fs.mkdtempSync(path.join(os.tmpdir(), 'saropa-id-'));
    try {
      const target = path.join(base, 'realfolder'); const link = path.join(base, 'linkfolder');
      fs.mkdirSync(target);
      // A junction needs no privilege on Windows; elsewhere the type is ignored.
      fs.symlinkSync(target, link, 'junction');
      Object.assign(who, { home: link, record: '/srv/recordhome', name: 'accountname' });
      const id = userIdentity();
      expect(id.aliases).toEqual(expect.arrayContaining([link, '/srv/recordhome', fs.realpathSync.native(target)]));
      expect(id.users).toEqual(expect.arrayContaining(['accountname', 'linkfolder', 'realfolder', 'recordhome']));
      expect(redact(`${fs.realpathSync.native(target)}${path.sep}x`, id)).toBe(`~${path.sep}x`);
    } finally {
      Object.assign(who, { home: '', record: '', name: '' });
      fs.rmSync(base, { recursive: true, force: true });
    }
  });
  it('takes the short form of the home from TEMP', () => {
    vi.stubEnv('TEMP', 'C:\\Users\\XY12AB~1\\AppData\\Local\\Temp');
    try { expect(userIdentity().aliases).toContain('C:\\Users\\XY12AB~1'); } finally { vi.unstubAllEnvs(); }
  });
  it('still works without an account record', () => {
    Object.assign(who, { home: '/home/solo', name: 'throw' });
    try { expect(userIdentity().users).toContain('solo'); } finally { Object.assign(who, { home: '', name: '' }); }
  });
});
