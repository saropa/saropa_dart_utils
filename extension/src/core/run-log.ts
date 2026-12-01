/** Run-log and last_run.json helpers for the .saropa_scan project directory. */
import * as fs from 'fs';
import * as path from 'path';
import { isFinding } from './cli';
import { isInsideRoot, readJsonCapped } from './safe-path';
import { Finding } from './types';

export const LOG_DIR = '.saropa_scan';

export function logDir(root: string): string { return path.join(root, LOG_DIR); }

export function appendRunLog(root: string, line: string, now = new Date()): void {
  if (!root) { return; } // no workspace folder: path.join('', ...) would write relative to the process cwd
  try {
    fs.mkdirSync(logDir(root), { recursive: true });
    fs.appendFileSync(path.join(logDir(root), 'run.log'), `${now.toISOString()} ${line}\n`);
  } catch { /* logging must never break scanning */ }
}

/** Read the CLI-written last_run.json; accepts an array or {findings:[]}. Returns undefined if absent/corrupt. */
export function readLastRun(root: string): Finding[] | undefined {
  // .saropa_scan/ is repo-controlled: size-capped, regular-file-only, and every entry schema- and path-validated.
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
