/** Glob validation, glob-to-regex matching and path-to-glob helpers for the exclude list. Pure, no vscode. */

export interface GlobCheck { ok: boolean; error?: string }

const MAX_GLOB_LEN = 200;

function balanced(g: string, open: string, close: string): boolean {
  let depth = 0;
  for (const c of g) {
    if (c === open) { depth++; }
    if (c === close) { depth--; }
    if (depth < 0) { return false; }
  }
  return depth === 0;
}

/** Validate a user-supplied exclude glob. Rejects patterns that are empty, absolute, escaping or match everything. */
export function validateGlob(raw: string): GlobCheck {
  const g = raw.trim();
  if (!g) { return { ok: false, error: 'Glob is empty.' }; }
  if (g.length > MAX_GLOB_LEN) { return { ok: false, error: `Glob is longer than ${MAX_GLOB_LEN} characters.` }; }
  if (/[\r\n\0]/.test(g)) { return { ok: false, error: 'Glob must be a single line.' }; }
  if (/^([a-zA-Z]:)?[\\/]/.test(g)) { return { ok: false, error: 'Use a workspace-relative glob, not an absolute path.' }; }
  if (g.includes('\\')) { return { ok: false, error: 'Use forward slashes (/) as separators.' }; }
  if (g.split('/').includes('..')) { return { ok: false, error: 'Glob must not contain ".." segments.' }; }
  if (/^(\*\*\/?)+(\*)?$|^\*$/.test(g)) { return { ok: false, error: 'This glob would exclude every file.' }; }
  if (!balanced(g, '{', '}')) { return { ok: false, error: 'Unbalanced braces { }.' }; }
  if (!balanced(g, '[', ']')) { return { ok: false, error: 'Unbalanced brackets [ ].' }; }
  return { ok: true };
}

/** NTFS and the default APFS volume are case-insensitive; Linux is not. Matching follows the host unless a caller says otherwise. */
export const defaultCaseInsensitive = (platform: string = process.platform): boolean => platform === 'win32' || platform === 'darwin';

function escapeRe(c: string): string { return c.replace(/[.+^$()|\\]/g, '\\$&'); }

/** Regex for a `*` or `**` at position i, plus how many extra glob characters it consumed. */
function starToRegex(glob: string, i: number): { re: string; skip: number } {
  if (glob[i + 1] !== '*') { return { re: '[^/]*', skip: 0 }; }
  return glob[i + 2] === '/' ? { re: '(?:.*/)?', skip: 2 } : { re: '.*', skip: 1 };
}

/** Convert a glob (`**`, `*`, `?`, `{a,b}`, `[abc]`) to an anchored RegExp matching workspace-relative paths. */
export function globToRegExp(glob: string, caseInsensitive = false): RegExp {
  let re = '';
  let braces = 0;
  for (let i = 0; i < glob.length; i++) {
    const c = glob[i];
    if (c === '*') {
      const star = starToRegex(glob, i);
      re += star.re;
      i += star.skip;
    } else if (c === '{') { braces++; re += '(?:';
    } else if (c === '}' && braces > 0) { braces--; re += ')';
    } else if (c === ',' && braces > 0) { re += '|';
    } else if (c === '?') { re += '[^/]';
    } else if (c === '[' || c === ']') { re += c;
    } else { re += escapeRe(c); }
  }
  return new RegExp(`^${re}$`, caseInsensitive ? 'i' : '');
}

/** A directory-style glob like `lib/gen/**` should also hide the directory's files; plain `a/b` matches a/b/**. */
export function matchesGlob(glob: string, relPath: string, caseInsensitive: boolean = defaultCaseInsensitive()): boolean {
  const p = relPath.replace(/\\/g, '/').replace(/^\.\//, '');
  const re = globToRegExp(glob.trim(), caseInsensitive);
  const fold = (x: string): string => (caseInsensitive ? x.toLowerCase() : x);
  return re.test(p) || re.test(`${p}/`) || (!/[*?{[]/.test(glob) && fold(p).startsWith(`${fold(glob.replace(/\/$/, ''))}/`));
}

export function matchesAny(globs: string[], relPath: string, caseInsensitive: boolean = defaultCaseInsensitive()): boolean {
  return globs.some((g) => validateGlob(g).ok && matchesGlob(g, relPath, caseInsensitive));
}

/** How many of `files` the glob matches (the Config screen preview). */
export function countMatches(glob: string, files: string[], caseInsensitive: boolean = defaultCaseInsensitive()): number {
  if (!validateGlob(glob).ok) { return 0; }
  let n = 0;
  for (const f of files) { if (matchesGlob(glob, f, caseInsensitive)) { n++; } }
  return n;
}

/** Glob for an Explorer selection: folders become `<rel>/**`, files stay as the exact relative path. */
export function globForPath(rel: string, isDirectory: boolean): string {
  const p = rel.replace(/\\/g, '/').replace(/^\.\//, '').replace(/\/+$/, '');
  return isDirectory ? `${p}/**` : p;
}
