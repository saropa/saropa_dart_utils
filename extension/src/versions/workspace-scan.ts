/** Finds every pubspec.yaml under a workspace folder and resolves the saropa_dart_utils dependency of each (async node fs, no vscode). */
import * as fs from 'fs/promises';
import * as path from 'path';
import { LockEntry, PubspecInfo, UTILS_PACKAGE, parseLock, parsePubspec } from './pubspec-parse';
import { ProjectUtilsInfo } from './version-info';

export const MAX_PUBSPECS = 200;
const MAX_DEPTH = 4;
const SKIP = new Set(['node_modules', 'build', 'ephemeral', 'Pods', 'coverage', 'dist', 'out']);

export interface FsLike {
  readFile(p: string): Promise<string | undefined>;
  listDir(p: string): Promise<{ name: string; isDir: boolean }[]>;
}

export const nodeFs: FsLike = {
  readFile: async (p) => { try { return await fs.readFile(p, 'utf8'); } catch { return undefined; } },
  listDir: async (p) => {
    try { return (await fs.readdir(p, { withFileTypes: true })).map((d) => ({ name: d.name, isDir: d.isDirectory() })); } catch { return []; }
  },
};

/** Directories (absolute) containing a pubspec.yaml, breadth-first, capped. Hidden and build folders are skipped. */
export async function findPubspecDirs(root: string, io: FsLike = nodeFs): Promise<string[]> {
  const found: string[] = [];
  let level = [root];
  for (let depth = 0; depth <= MAX_DEPTH && level.length > 0 && found.length < MAX_PUBSPECS; depth++) {
    const next: string[] = [];
    for (const dir of level) {
      const entries = await io.listDir(dir);
      if (entries.some((e) => !e.isDir && e.name === 'pubspec.yaml')) { found.push(dir); }
      for (const e of entries) {
        if (e.isDir && !e.name.startsWith('.') && !SKIP.has(e.name)) { next.push(path.join(dir, e.name)); }
      }
    }
    level = next;
  }
  return found.slice(0, MAX_PUBSPECS);
}

/** The nearest pubspec.lock at or above `dir`, not leaving `root`. */
async function readLock(dir: string, root: string, io: FsLike): Promise<Map<string, LockEntry>> {
  let cur = dir;
  for (;;) {
    const text = await io.readFile(path.join(cur, 'pubspec.lock'));
    if (text !== undefined) { return parseLock(text); }
    if (cur === root || path.dirname(cur) === cur) { return new Map(); }
    cur = path.dirname(cur);
  }
}

const posix = (p: string): string => p.split(path.sep).join('/');

/** Pure assembly of one project row (also used by tests). */
export function toProjectInfo(rel: string, spec: PubspecInfo, lock: Map<string, LockEntry>): ProjectUtilsInfo {
  const dep = spec.override ?? spec.dependency;
  const locked = lock.get(UTILS_PACKAGE);
  return {
    pubspec: rel,
    name: spec.name,
    hasFlutter: spec.hasFlutter,
    aggregator: spec.workspaceMembers.length > 0,
    installed: dep !== undefined || locked !== undefined,
    section: spec.dependency?.section ?? spec.override?.section,
    source: locked && locked.source !== 'unknown' ? (locked.source as ProjectUtilsInfo['source']) : dep?.source,
    constraint: spec.dependency?.constraint,
    resolved: locked?.version,
    overridden: spec.override !== undefined,
  };
}

/** One row per pubspec under `root`. A pubspec named saropa_dart_utils (the package itself) is skipped. */
export async function scanWorkspaceFolder(root: string, io: FsLike = nodeFs): Promise<ProjectUtilsInfo[]> {
  const out: ProjectUtilsInfo[] = [];
  for (const dir of await findPubspecDirs(root, io)) {
    const text = await io.readFile(path.join(dir, 'pubspec.yaml'));
    if (text === undefined) { continue; }
    const spec = parsePubspec(text);
    if (spec.name === UTILS_PACKAGE) { continue; }
    out.push(toProjectInfo(posix(path.relative(root, path.join(dir, 'pubspec.yaml'))), spec, await readLock(dir, root, io)));
  }
  return out;
}
