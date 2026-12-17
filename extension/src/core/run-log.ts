/** Run-log and last_run.json helpers for the .saropa/scan project directory. */
import * as fs from 'fs';
import * as path from 'path';
import { isFinding } from './cli';
import { isInsideRoot, readJsonCapped } from './safe-path';
import { Finding } from './types';

/** Shared per-project parent (`<root>/.saropa/`); other Saropa tools keep data in sibling entries that must never be touched. */
export const STATE_PARENT_DIR = '.saropa';
/** Scanner-owned child of the shared parent. */
export const STATE_LEAF_DIR = 'scan';
/** Per-project state dir relative to the root (POSIX separators; path.join normalises). Single source of truth, mirrors `stateDirName` in tool/scanner/lib/src/state_dir.dart. */
export const LOG_DIR = `${STATE_PARENT_DIR}/${STATE_LEAF_DIR}`;
/** Pre-migration location; only the migration below may name it. */
export const LEGACY_LOG_DIR = '.saropa_scan';

const migratedRoots = new Set<string>();

const lstatType = (p: string): 'dir' | 'link' | 'file' | 'none' => {
  try {
    const st = fs.lstatSync(p);
    if (st.isSymbolicLink()) { return 'link'; }
    return st.isDirectory() ? 'dir' : 'file';
  } catch { return 'none'; }
};

/** Move one entry; rename first, copy+delete only when rename fails (e.g. across volumes). Never follows links (copy skips them). */
function moveEntry(from: string, to: string): void {
  try { fs.renameSync(from, to); } catch {
    fs.cpSync(from, to, { recursive: true, errorOnExist: true, filter: (src) => lstatType(src) !== 'link' });
    fs.rmSync(from, { recursive: true, force: true });
  }
}

/**
 * Relocate `<root>/.saropa_scan` to `<root>/.saropa/scan` once per root (mirrors `migrateLegacyState` in the CLI,
 * so the extension still works when it reads the dir before any CLI run). The legacy entry must be a real directory
 * (a symlink is never followed) and `.saropa` must be a real directory or absent. When both exist only entries
 * missing in the new dir move; conflicts and links stay. Never throws: logging/reading must not fail on migration.
 */
export function migrateLegacyLogDir(root: string): void {
  if (!root || migratedRoots.has(root)) { return; }
  migratedRoots.add(root);
  try {
    const old = path.join(root, LEGACY_LOG_DIR);
    if (lstatType(old) !== 'dir') { return; }
    const parent = path.join(root, STATE_PARENT_DIR);
    const pt = lstatType(parent);
    if (pt === 'none') { fs.mkdirSync(parent); } else if (pt !== 'dir') { return; }
    const fresh = path.join(root, LOG_DIR);
    const ft = lstatType(fresh);
    if (ft === 'none') { moveEntry(old, fresh); return; }
    if (ft !== 'dir') { return; }
    for (const name of fs.readdirSync(old)) {
      const src = path.join(old, name);
      const dest = path.join(fresh, name);
      if (lstatType(src) === 'link' || lstatType(dest) !== 'none') { continue; } // never move links; new location wins conflicts
      moveEntry(src, dest);
    }
    try { fs.rmdirSync(old); } catch { /* still holds conflicts or links */ }
  } catch { /* best effort */ }
}

export function logDir(root: string): string { migrateLegacyLogDir(root); return path.join(root, LOG_DIR); }

export function appendRunLog(root: string, line: string, now = new Date()): void {
  if (!root) { return; } // no workspace folder: path.join('', ...) would write relative to the process cwd
  try {
    fs.mkdirSync(logDir(root), { recursive: true });
    fs.appendFileSync(path.join(logDir(root), 'run.log'), `${now.toISOString()} ${line}\n`);
  } catch { /* logging must never break scanning */ }
}

/** Read the CLI-written last_run.json; accepts an array or {findings:[]}. Returns undefined if absent/corrupt. */
export function readLastRun(root: string): Finding[] | undefined {
  // .saropa/scan/ is repo-controlled: size-capped, regular-file-only, and every entry schema- and path-validated.
  const file = path.join(logDir(root), 'last_run.json');
  if (!isInsideRoot(root, file)) { return undefined; }
  const raw = readJsonCapped(file);
  const list = Array.isArray(raw) ? raw : (raw as { findings?: unknown } | undefined)?.findings;
  return Array.isArray(list) ? list.filter(isFinding) : undefined;
}

export function writeLastRun(root: string, findings: Finding[], now = new Date()): void {
  if (!root) { return; }
  try {
    const dir = logDir(root);
    fs.mkdirSync(path.join(dir, 'history'), { recursive: true });
    const body = JSON.stringify({ timestamp: now.toISOString(), findings }, null, 2);
    fs.writeFileSync(path.join(dir, 'last_run.json'), body);
    fs.writeFileSync(path.join(dir, 'history', `${now.toISOString().replace(/[:.]/g, '-')}.json`), body);
  } catch { /* best effort */ }
}

export function reportPath(root: string): string | undefined {
  for (const n of ['report.html', 'last_run.html']) {
    const p = path.join(logDir(root), n);
    if (fs.existsSync(p) && isInsideRoot(root, p)) {return p;}
  }
  return undefined;
}
