/**
 * Line-based pubspec.yaml / pubspec.lock readers for the one package we care about (pure, no YAML library).
 * Only the shapes pub itself writes or documents are handled; anything else yields "unknown", never a throw.
 */
export const UTILS_PACKAGE = 'saropa_dart_utils';

export type DepSource = 'hosted' | 'path' | 'git' | 'unknown';
export type DepSection = 'dependencies' | 'dev_dependencies' | 'dependency_overrides';

export interface UtilsDependency { section: DepSection; source: DepSource; constraint?: string; path?: string; git?: string }
export interface PubspecInfo {
  name?: string;
  /** True when the package depends on the Flutter SDK (decides `flutter pub` over `dart pub`). */
  hasFlutter: boolean;
  /** From `dependencies`, else `dev_dependencies`. */
  dependency?: UtilsDependency;
  /** From `dependency_overrides` (pins the package regardless of `dependency`). */
  override?: UtilsDependency;
  /** Literal `workspace:` entries (Dart 3.6+ pub workspaces); may include globs for melos-style layouts. */
  workspaceMembers: string[];
  /** `resolution: workspace`: the lockfile lives in the workspace root. */
  resolvesToWorkspace: boolean;
}

interface Line { indent: number; text: string }

const unquote = (s: string): string => s.trim().replace(/^(["'])(.*)\1$/, '$2');

/** The text before a comment: a `#` at line start or after whitespace, outside quotes, begins one. */
function stripComment(raw: string): string {
  let q = '';
  for (let i = 0; i < raw.length; i++) {
    const ch = raw[i];
    if (q) { q = ch === q ? '' : q; continue; }
    if (ch === '"' || ch === "'") { q = ch; continue; }
    if (ch === '#' && (i === 0 || /\s/.test(raw[i - 1]))) { return raw.slice(0, i); }
  }
  return raw;
}

/** Drop comments and blank lines. */
function toLines(src: string): Line[] {
  const out: Line[] = [];
  for (const raw of src.split(/\r\n?|\n/)) {
    const text = stripComment(raw);
    if (text.trim() === '' || text.trim() === '---') { continue; }
    out.push({ indent: text.length - text.trimStart().length, text: text.trim() });
  }
  return out;
}

/** The child lines of top-level key `key`, plus its inline value. */
function block(lines: Line[], key: string): { inline: string; children: Line[] } | undefined {
  for (let i = 0; i < lines.length; i++) {
    const l = lines[i];
    if (l.indent !== 0 || !l.text.startsWith(`${key}:`)) { continue; }
    const children: Line[] = [];
    for (let j = i + 1; j < lines.length && lines[j].indent > 0; j++) { children.push(lines[j]); }
    return { inline: unquote(l.text.slice(key.length + 1)), children };
  }
  return undefined;
}

/** Entries at the shallowest indent of `children`: `key: inline` plus their own children. */
function entries(children: Line[]): { key: string; inline: string; sub: Line[] }[] {
  if (children.length === 0) { return []; }
  const base = Math.min(...children.map((c) => c.indent));
  const out: { key: string; inline: string; sub: Line[] }[] = [];
  for (const c of children) {
    if (c.indent === base) {
      const m = /^("[^"]+"|'[^']+'|[^:\s]+)\s*:\s*(.*)$/.exec(c.text);
      if (m) { out.push({ key: unquote(m[1]), inline: unquote(m[2]), sub: [] }); }
    } else if (out.length > 0) { out[out.length - 1].sub.push(c); }
  }
  return out;
}

const subValue = (sub: Line[], key: string): string | undefined => {
  const hit = entries(sub).find((e) => e.key === key);
  return hit ? hit.inline : undefined;
};

function parseDependency(inline: string, sub: Line[], section: DepSection): UtilsDependency {
  if (inline !== '') {
    // `saropa_dart_utils: ^2.0.0`, `any`, `">=2.0.0 <3.0.0"`.
    return { section, source: 'hosted', constraint: inline };
  }
  const path = subValue(sub, 'path');
  if (path !== undefined) { return { section, source: 'path', path }; }
  const gitEntry = entries(sub).find((e) => e.key === 'git');
  if (gitEntry) { return { section, source: 'git', git: gitEntry.inline || subValue(gitEntry.sub, 'url') }; }
  const hosted = entries(sub).find((e) => e.key === 'hosted');
  const version = subValue(sub, 'version');
  if (hosted || version !== undefined) { return { section, source: 'hosted', constraint: version }; }
  return { section, source: 'unknown' };
}

function findDep(lines: Line[], section: DepSection): UtilsDependency | undefined {
  const b = block(lines, section);
  const hit = b && entries(b.children).find((e) => e.key === UTILS_PACKAGE);
  return hit ? parseDependency(hit.inline, hit.sub, section) : undefined;
}

function dependsOnFlutter(lines: Line[]): boolean {
  for (const section of ['dependencies', 'dev_dependencies']) {
    const b = block(lines, section);
    const fl = b && entries(b.children).find((e) => e.key === 'flutter');
    if (fl && (fl.inline === '' ? subValue(fl.sub, 'sdk') === 'flutter' : false)) { return true; }
  }
  return false;
}

export function parsePubspec(text: string): PubspecInfo {
  const lines = toLines(text);
  const members = block(lines, 'workspace')?.children
    .map((c) => /^-\s*(.+)$/.exec(c.text)?.[1]).filter((x): x is string => !!x).map(unquote) ?? [];
  const name = block(lines, 'name')?.inline;
  return {
    name: name || undefined,
    hasFlutter: dependsOnFlutter(lines),
    dependency: findDep(lines, 'dependencies') ?? findDep(lines, 'dev_dependencies'),
    override: findDep(lines, 'dependency_overrides'),
    workspaceMembers: members,
    resolvesToWorkspace: block(lines, 'resolution')?.inline === 'workspace',
  };
}

export interface LockEntry { version: string; source: string }

/** `pubspec.lock` -> package name to resolved version and source (`hosted`, `path`, `git`, `sdk`). */
export function parseLock(text: string): Map<string, LockEntry> {
  const out = new Map<string, LockEntry>();
  const lines = toLines(text);
  const pk = block(lines, 'packages');
  if (!pk) { return out; }
  for (const e of entries(pk.children)) {
    const version = subValue(e.sub, 'version');
    if (version) { out.set(e.key, { version, source: subValue(e.sub, 'source') ?? 'unknown' }); }
  }
  return out;
}
