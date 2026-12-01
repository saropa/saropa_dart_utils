/** Node implementations of the injected CLI dependencies: PATH lookup, https download with redirects, SHA-256, process-tree kill. */
import { ChildProcess, execFile, spawn } from 'child_process';
import * as crypto from 'crypto';
import * as fs from 'fs';
import * as fsp from 'fs/promises';
import * as https from 'https';
import * as path from 'path';
import { DiscoveryDeps, joinLike } from './cli-discovery';
import { DownloadDeps, isAllowedDownloadUrl } from './cli-manifest';

export async function isExecutableFile(p: string, platform: string = process.platform): Promise<boolean> {
  try {
    const st = await fsp.stat(p);
    if (!st.isFile()) { return false; }
    if (platform !== 'win32') { await fsp.access(p, fs.constants.X_OK); }
    return true;
  } catch { return false; }
}

/** PATH lookup; Windows env copies may spell the variable `Path`. */
export async function whichOnPath(name: string, env: NodeJS.ProcessEnv = process.env): Promise<string | undefined> {
  const pathVar = env.PATH ?? env.Path ?? env[Object.keys(env).find((k) => k.toUpperCase() === 'PATH') ?? ''] ?? '';
  for (const dir of pathVar.split(path.delimiter).filter(Boolean)) {
    // joinLike: PATH entries keep their own separator style (injected env may be posix-style on a Windows host).
    const p = joinLike(dir, name);
    if (await isExecutableFile(p)) { return p; }
  }
  return undefined;
}

export const nodeDiscoveryFs = (): Pick<DiscoveryDeps, 'isFile' | 'listDir' | 'which'> => ({
  isFile: (p) => isExecutableFile(p),
  listDir: async (p) => { try { return await fsp.readdir(p); } catch { return []; } },
  which: (n) => whichOnPath(n),
});

/** GET with at most 5 redirects; every hop must itself be an allowed https URL. */
function get(url: string, hops = 0): Promise<import('http').IncomingMessage> {
  return new Promise((resolve, reject) => {
    if (!isAllowedDownloadUrl(url)) { reject(new Error(`Refused download URL: ${url}`)); return; }
    const req = https.get(url, { headers: { 'user-agent': 'saropa-utils-vscode' } }, (res) => {
      const loc = res.headers.location;
      if (res.statusCode && res.statusCode >= 300 && res.statusCode < 400 && loc) {
        res.resume();
        if (hops >= 5) { reject(new Error('Too many redirects')); return; }
        get(new URL(loc, url).toString(), hops + 1).then(resolve, reject);
        return;
      }
      if (res.statusCode !== 200) { res.resume(); reject(new Error(`HTTP ${res.statusCode ?? '?'} for ${url}`)); return; }
      resolve(res);
    });
    req.setTimeout(30_000, () => req.destroy(new Error('Download timed out')));
    req.on('error', reject);
  });
}

export const sha256File = (p: string): Promise<string> => new Promise((resolve, reject) => {
  const h = crypto.createHash('sha256');
  fs.createReadStream(p).on('data', (c) => h.update(c)).on('error', reject).on('end', () => resolve(h.digest('hex')));
});

export function nodeDownloadIo(tmpDir: string, installDir: (version: string) => string, platform: string = process.platform): Omit<DownloadDeps, 'confirm'> {
  return {
    fetchText: async (url, max) => {
      const res = await get(url); let n = 0; const parts: Buffer[] = [];
      for await (const c of res) { n += (c as Buffer).length; if (n > max) { res.destroy(); throw new Error('Response too large'); } parts.push(c as Buffer); }
      return Buffer.concat(parts).toString('utf8');
    },
    fetchToFile: async (url, dest, max) => {
      await fsp.mkdir(path.dirname(dest), { recursive: true });
      const res = await get(url); let n = 0;
      const out = fs.createWriteStream(dest, { mode: 0o700 });
      try {
        for await (const c of res) { n += (c as Buffer).length; if (n > max) { throw new Error('Download too large'); } if (!out.write(c)) { await new Promise<void>((r) => out.once('drain', () => r())); } }
        await new Promise<void>((r, j) => out.end((e?: Error | null) => (e ? j(e) : r())));
      } catch (e) { out.destroy(); await fsp.rm(dest, { force: true }); throw e; }
    },
    sha256File,
    install: async (tmp, asset) => {
      const dir = installDir(asset.version);
      await fsp.mkdir(dir, { recursive: true });
      // joinLike: must equal the path discovery's cachedBinary builds, or the installed binary is not found.
      const dest = joinLike(dir, platform === 'win32' ? 'saropa_scan.exe' : 'saropa_scan');
      await fsp.rename(tmp, dest);
      if (platform !== 'win32') { await fsp.chmod(dest, 0o755); }
      return dest;
    },
    remove: (p) => fsp.rm(p, { force: true }),
    tmpPath: (a) => joinLike(tmpDir, `saropa_scan-${a.version}-${a.platform}.download`),
  };
}

/**
 * Kill the child and everything it started. POSIX children are spawned `detached` (their own process group), so the
 * negative pid reaches grandchildren (isolates, `dart` helpers); Windows uses `taskkill /T`. Escalates to SIGKILL after 3s.
 */
export function killTree(child: ChildProcess, platform: string = process.platform): void {
  const pid = child.pid;
  if (!pid || child.exitCode !== null) { return; }
  if (platform === 'win32') { execFile('taskkill', ['/pid', String(pid), '/T', '/F'], { windowsHide: true }, (err) => { if (err) { try { child.kill(); } catch { /* already gone */ } } }); return; }
  const send = (sig: NodeJS.Signals): void => { try { process.kill(-pid, sig); } catch { try { child.kill(sig); } catch { /* already gone */ } } };
  send('SIGTERM');
  const t = setTimeout(() => { if (child.exitCode === null && child.signalCode === null) { send('SIGKILL'); } }, 3000);
  t.unref();
}

/** `<exe> [args] scan --help`, once per executable; undefined when it cannot be run within 10s. */
export function probeHelp(exe: string, args: string[]): Promise<string | undefined> {
  return new Promise((resolve) => {
    let out = '';
    try {
      const child = spawn(exe, [...args, 'scan', '--help'], { shell: false, windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] });
      const t = setTimeout(() => { child.kill(); resolve(undefined); }, 10_000);
      child.stdout.on('data', (d: Buffer) => { if (out.length < 100_000) { out += d.toString(); } });
      child.stderr.on('data', (d: Buffer) => { if (out.length < 100_000) { out += d.toString(); } });
      child.on('error', () => { clearTimeout(t); resolve(undefined); });
      child.on('close', () => { clearTimeout(t); resolve(out || undefined); });
    } catch { resolve(undefined); }
  });
}
