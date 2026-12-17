import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { describe, expect, it } from 'vitest';
import { logDir, migrateLegacyLogDir } from '../core/run-log';

// Each case uses a fresh temp root: migration is memoised per root, so a reused root would hide a regression.
const tmpRoot = (): string => fs.mkdtempSync(path.join(os.tmpdir(), 'saropa-mig-'));

describe('legacy .saropa_scan migration (extension side)', () => {
  it('moves a real legacy dir to .saropa/scan and keeps sibling .saropa data', () => {
    const root = tmpRoot();
    fs.mkdirSync(path.join(root, '.saropa', 'other'), { recursive: true });
    fs.mkdirSync(path.join(root, '.saropa_scan'));
    fs.writeFileSync(path.join(root, '.saropa_scan', 'run.log'), 'log');
    expect(logDir(root)).toBe(path.join(root, '.saropa', 'scan'));
    expect(fs.readFileSync(path.join(root, '.saropa', 'scan', 'run.log'), 'utf8')).toBe('log');
    expect(fs.existsSync(path.join(root, '.saropa_scan'))).toBe(false);
    expect(fs.existsSync(path.join(root, '.saropa', 'other'))).toBe(true);
  });
  it('merges only missing entries when both dirs exist', () => {
    const root = tmpRoot();
    fs.mkdirSync(path.join(root, '.saropa_scan'));
    fs.mkdirSync(path.join(root, '.saropa', 'scan'), { recursive: true });
    fs.writeFileSync(path.join(root, '.saropa_scan', 'a.json'), 'old');
    fs.writeFileSync(path.join(root, '.saropa_scan', 'b.json'), 'old-b');
    fs.writeFileSync(path.join(root, '.saropa', 'scan', 'b.json'), 'new-b');
    migrateLegacyLogDir(root);
    expect(fs.readFileSync(path.join(root, '.saropa', 'scan', 'a.json'), 'utf8')).toBe('old');
    expect(fs.readFileSync(path.join(root, '.saropa', 'scan', 'b.json'), 'utf8')).toBe('new-b');
    expect(fs.readFileSync(path.join(root, '.saropa_scan', 'b.json'), 'utf8')).toBe('old-b');
  });
  it('is a no-op when there is no legacy dir', () => {
    const root = tmpRoot();
    migrateLegacyLogDir(root);
    expect(fs.existsSync(path.join(root, '.saropa'))).toBe(false);
  });
  it('never follows a symlinked legacy dir', () => {
    const root = tmpRoot();
    const outside = tmpRoot();
    try { fs.symlinkSync(outside, path.join(root, '.saropa_scan'), 'junction'); } catch { return; } // symlinks unavailable on this host
    migrateLegacyLogDir(root);
    expect(fs.existsSync(path.join(root, '.saropa', 'scan'))).toBe(false);
    expect(fs.lstatSync(path.join(root, '.saropa_scan')).isSymbolicLink()).toBe(true);
  });
});
