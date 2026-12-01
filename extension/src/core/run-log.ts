/** Run-log and last_run.json helpers for the .saropa_scan project directory. */
import * as fs from 'fs';
import * as path from 'path';
import { Finding } from './types';

export const LOG_DIR = '.saropa_scan';

export function logDir(root: string): string { return path.join(root, LOG_DIR); }

export function appendRunLog(root: string, line: string, now = new Date()): void {
  try {
    fs.mkdirSync(logDir(root), { recursive: true });
    fs.appendFileSync(path.join(logDir(root), 'run.log'), `${now.toISOString()} ${line}\n`);
  } catch { /* logging must never break scanning */ }
}

/** Read the CLI-written last_run.json; accepts an array or {findings:[]}. Returns undefined if absent/corrupt. */
export function readLastRun(root: string): Finding[] | undefined {
  try {
    const raw = JSON.parse(fs.readFileSync(path.join(logDir(root), 'last_run.json'), 'utf8')) as unknown;
    if (Array.isArray(raw)) {return raw as Finding[];}
    const f = (raw as { findings?: unknown })?.findings;
    return Array.isArray(f) ? (f as Finding[]) : undefined;
  } catch { return undefined; }
}

export function writeLastRun(root: string, findings: Finding[], now = new Date()): void {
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
    if (fs.existsSync(p)) {return p;}
  }
  return undefined;
}
