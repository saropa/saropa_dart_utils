/**
 * "Only one window checks" as files in extension storage (pure of vscode). globalState has no compare-and-set; creating a file
 * that must not exist yet (`wx`) is atomic across processes. Claims are numbered: taking over a dead window's claim means
 * creating the next number, so of several windows that all see it stale exactly one creates it. Nothing fresh is taken over.
 */
import * as fs from 'fs';
import * as path from 'path';

/** A claim this old belongs to a window that died. Longer than the two time-limited scanner calls a check can make. */
export const CLAIM_TTL_MS = 5 * 60_000;

export interface ClaimLock {
  /** True when this window now holds the claim. Throws when extension storage cannot be written. */
  acquire(): boolean;
  /** Removes this window's claim, and only this window's. Synchronous, so it completes during deactivation. */
  release(): void;
}

/** `dir` is extension storage, `version` keeps an older version's claim from blocking, `owner` identifies this window. */
export interface ClaimSite { dir: string; version: string; owner: string }

/** File name stem of one version's claims. */
const stem = (s: ClaimSite): string => `self-check-${s.version.replace(/[^\w.-]/g, '_')}.claim.`;
const file = (s: ClaimSite, n: number): string => path.join(s.dir, `${stem(s)}${n}`);

/** Numbers of the claims on disk. */
function numbers(s: ClaimSite): number[] {
  const head = stem(s);
  return fs.readdirSync(s.dir).filter((f) => f.startsWith(head) && /^\d+$/.test(f.slice(head.length))).map((f) => Number(f.slice(head.length)));
}

/**
 * Age comes from the file's own time, so a claim whose text is not written yet already counts. Compared in both directions, so a
 * clock set backwards cannot leave a claim fresh forever. A claim that vanished is not fresh.
 */
function fresh(p: string): boolean {
  try { return Math.abs(Date.now() - fs.statSync(p).mtimeMs) < CLAIM_TTL_MS; } catch { return false; }
}

/** Best effort: a claim that cannot be removed (antivirus holding it) expires by itself. */
function remove(p: string): void {
  try { fs.unlinkSync(p); } catch { /* already gone, or expires */ }
}

/** The atomic step. False when another window created this number first. */
function create(p: string, owner: string): boolean {
  try {
    fs.writeFileSync(p, owner, { flag: 'wx' });
    return true;
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === 'EEXIST') { return false; }
    throw e;
  }
}

/**
 * After creating `mine`, looks again: a window that listed the folder at a different moment may have created another number.
 * Each creator looks after creating, so of two at least one sees the other and backs off. Dead claims are cleared away.
 */
function alone(s: ClaimSite, mine: string): boolean {
  const others = numbers(s).map((n) => file(s, n)).filter((p) => p !== mine);
  if (others.some(fresh)) { remove(mine); return false; }
  others.forEach(remove);
  return true;
}

/** Creates the number after the highest one, unless that one is still fresh. Returns the claim file now held. */
function take(s: ClaimSite): string | undefined {
  fs.mkdirSync(s.dir, { recursive: true });
  const top = Math.max(-1, ...numbers(s));
  if (top >= 0 && fresh(file(s, top))) { return undefined; }
  const mine = file(s, top + 1);
  return create(mine, s.owner) && alone(s, mine) ? mine : undefined;
}

/** The owner is read back because numbers start over once the folder is empty: the same name can belong to a later window. */
function owns(p: string, owner: string): boolean {
  try { return fs.readFileSync(p, 'utf8') === owner; } catch { return false; }
}

export function claimLock(site: ClaimSite): ClaimLock {
  let held: string | undefined;
  return {
    acquire: () => { held ??= take(site); return held !== undefined; },
    release: () => {
      if (held && owns(held, site.owner)) { remove(held); }
      held = undefined;
    },
  };
}
