/** Path and file-size guards for data read from `.saropa_scan/` or CLI output (both untrusted: the repo controls them). */
import * as fs from 'fs';
import * as path from 'path';

/** Cap on any JSON file read from `.saropa_scan/` so a hostile repo cannot exhaust extension-host memory. */
export const MAX_JSON_BYTES = 32 * 1024 * 1024;

/** Workspace-relative paths only (lexical): reject absolute paths, drive letters, UNC, NULs, `~` and `..` segments. */
export function isSafeRelativePath(p: string): boolean {
  if (typeof p !== 'string' || !p || p.length > 1024 || p.includes('\0')) { return false; }
  if (/^([a-zA-Z]:)?[\\/]/.test(p) || /^[a-zA-Z]:/.test(p)) { return false; }
  return !p.split(/[\\/]/).includes('..');
}

const within = (parent: string, child: string): boolean => {
  const rel = path.relative(parent, child);
  return rel === '' || (!rel.startsWith('..') && !path.isAbsolute(rel));
};

/**
 * Resolve `rel` under `root` and require the real (symlink-resolved) target to stay inside the real root.
 * Returns the absolute real path, or undefined when unsafe or missing.
 */
export function resolveInsideWorkspace(root: string, rel: string): string | undefined {
  if (!root || !isSafeRelativePath(rel)) { return undefined; }
  try {
    const realRoot = fs.realpathSync(root);
    const real = fs.realpathSync(path.resolve(realRoot, rel));
    return within(realRoot, real) ? real : undefined;
  } catch { return undefined; }
}

/** Read and parse a JSON file only if it is a regular file within the size cap; undefined otherwise. */
export function readJsonCapped(file: string, maxBytes = MAX_JSON_BYTES): unknown {
  try {
    const st = fs.statSync(file);
    if (!st.isFile() || st.size > maxBytes) { return undefined; }
    return JSON.parse(fs.readFileSync(file, 'utf8')) as unknown;
  } catch { return undefined; }
}

/** True when `file` resolves (after symlinks) inside `root`. */
export function isInsideRoot(root: string, file: string): boolean {
  try { return within(fs.realpathSync(root), fs.realpathSync(file)); } catch { return false; }
}
