/**
 * Self-setup: build the scanner from its Dart source when no binary is bundled, on PATH, cached or downloadable (pure; fs and
 * process execution are injected). Exists because the `scanner-v<ver>` GitHub release may not be published, and `dart run` from a
 * workspace without the package fails with "Could not find package saropa_scan"; users must never have to edit settings or run
 * commands to get a working scanner.
 *
 * Security model (each point closes a finding from the security review of the first version):
 *  - Workspace Trust is required before anything is probed, offered or run (`trusted` is injected so the gate is testable).
 *  - Source comes ONLY from <extensionPath>/scanner-src, shipped inside the extension. A workspace `tool/scanner` is never built:
 *    an untrusted repo could otherwise plant source that is compiled and later run in every trusted workspace.
 *  - The cache key is a SHA-256 of the source content (`built-<16 hex>`), not the pubspec version, so a same-version source with
 *    different code can never reuse (or poison) another build, and any source change forces exactly one rebuild.
 *  - The build runs in a private COPY under extension storage, so `pub get`/`compile` never write into a user repo or the
 *    extension install folder.
 *  - Each build has its own random work dir and is moved into place with one atomic rename; a finished build dir is never deleted,
 *    because another window may be running that binary.
 */
import * as crypto from 'crypto';
import { BUILT_PREFIX, DiscoveryDeps, exeName, joinLike, resolveDartLauncher } from './cli-discovery';

/** What makes a build impossible; mapped to plain-language text by the vscode layer (cli-setup-messages.ts). */
export type BuildBlocker = 'untrusted' | 'no-dart' | 'no-source' | 'no-storage';

/** `hash` is the content key (first 16 hex of SHA-256); `version` is for display only and never part of a path. */
export interface ScannerSource { dir: string; version: string; hash: string }

export interface BuildProbeDeps extends Pick<DiscoveryDeps, 'platform' | 'which' | 'isFile'> {
  extensionPath: string;
  storagePath?: string;
  /** vscode.workspace.isTrusted at probe time; false blocks the whole build path before any file or PATH lookup. */
  trusted: boolean;
  /** True when `p` is an existing regular file (no executable check: pubspec.yaml and .dart files are plain text). */
  exists(p: string): Promise<boolean>;
  /** File contents, or undefined when missing/unreadable. */
  readText(p: string): Promise<string | undefined>;
  /** Raw bytes for hashing, or undefined when missing/unreadable. */
  readBytes(p: string): Promise<Uint8Array | undefined>;
  /** Regular files under `dir`, recursive, as `/`-separated relative paths ([] when `dir` is missing); symlinks are not followed. */
  listFiles(dir: string): Promise<string[]>;
  /** Random token for the per-build work dir, so two windows building at once never share (or delete) each other's files. */
  randomSuffix(): string;
}

export type BuildPlan =
  | { ok: true; dart: string; source: ScannerSource; out: string; outDir: string; cliDir: string; workDir: string; srcCopy: string; partialDir: string; relOut: string }
  | { ok: false; blockers: BuildBlocker[]; source?: ScannerSource };

/** Version string safe to show; anything else (quotes, slashes, `..`) is refused rather than sanitized. */
const SAFE_VERSION = /^[0-9A-Za-z][0-9A-Za-z.+-]*$/;

/** `version:` from a pubspec, only when the package is saropa_scan (never build an unrelated folder). */
export function parseScannerPubspec(text: string): string | undefined {
  if (!/^name:\s*['"]?saropa_scan['"]?\s*(#.*)?$/m.test(text)) { return undefined; }
  const v = /^version:\s*['"]?([^\s'"#]+)/m.exec(text)?.[1];
  return v && SAFE_VERSION.test(v) && !v.includes('..') ? v : undefined;
}

/**
 * Content key of a scanner source folder: SHA-256 over pubspec.yaml, pubspec.lock, lib/** and bin/** (sorted relative paths,
 * each framed as `path\0length\0bytes` so moving bytes between files changes the hash), first 16 hex chars.
 */
export async function hashScannerSource(d: Pick<BuildProbeDeps, 'listFiles' | 'readBytes'>, dir: string): Promise<string> {
  const rels = ['pubspec.yaml', 'pubspec.lock'];
  for (const sub of ['lib', 'bin']) { rels.push(...(await d.listFiles(joinLike(dir, sub))).map((r) => `${sub}/${r}`)); }
  const h = crypto.createHash('sha256');
  // Default sort compares UTF-16 code units: identical order on every host and locale, so the key is stable across machines.
  for (const rel of [...new Set(rels)].sort()) {
    const bytes = await d.readBytes(joinLike(dir, ...rel.split('/')));
    // pubspec.lock is optional in the bundle; a missing file contributes nothing rather than failing the probe.
    if (!bytes) { continue; }
    h.update(`${rel}\0${bytes.length}\0`);
    h.update(bytes);
  }
  return h.digest('hex').slice(0, 16);
}

/**
 * The scanner source bundled with the extension, or undefined. Deliberately the ONLY location: the workspace `tool/scanner` was
 * removed because building workspace-controlled code would let a malicious repo poison the shared cache.
 */
export async function findScannerSource(d: BuildProbeDeps): Promise<ScannerSource | undefined> {
  const dir = joinLike(d.extensionPath, 'scanner-src');
  const text = await d.readText(joinLike(dir, 'pubspec.yaml'));
  const version = text === undefined ? undefined : parseScannerPubspec(text);
  // The entry point must exist too, or `dart compile exe` would fail after a slow `pub get`.
  if (!version || !(await d.exists(joinLike(dir, 'bin', 'saropa_scan.dart')))) { return undefined; }
  return { dir, version, hash: await hashScannerSource(d, dir) };
}

/** Absolute dart launcher, or undefined. On Windows resolveDartLauncher returns the bare 'dart.exe' only when nothing was found. */
export async function findDart(d: Pick<DiscoveryDeps, 'platform' | 'which' | 'isFile'>): Promise<string | undefined> {
  if (d.platform !== 'win32') { return d.which('dart'); }
  const exe = await resolveDartLauncher(d, 'dart');
  return exe === 'dart.exe' ? undefined : exe;
}

/** Path discovery checks for the build of source `hash` (single source of truth shared with planBuild). */
export const builtExePath = (storagePath: string, hash: string, platform: string): string =>
  joinLike(storagePath, 'cli', `${BUILT_PREFIX}${hash}`, exeName(platform));

/**
 * `-o` target, RELATIVE to the source copy. A Flutter `dart.bat` runs through cmd.exe, whose argument allowlist (BATCH_SAFE in
 * spawn-safety.ts) rejects `+ ( )` and non-ASCII; the storage path can contain all of them (e.g. a non-ASCII user name), so an
 * absolute -o would be refused. A short ASCII relative path always passes; the exe is moved into the cache afterwards.
 */
export const relOutPath = (platform: string): string => `build/${exeName(platform)}`;

/** Decide whether a build is possible and where it goes; lists EVERY blocker so the message can say exactly what is missing. */
export async function planBuild(d: BuildProbeDeps): Promise<BuildPlan> {
  // Trust first and alone: an untrusted window must not even look for Dart or read source, let alone offer a build.
  if (!d.trusted) { return { ok: false, blockers: ['untrusted'] }; }
  const blockers: BuildBlocker[] = [];
  const dart = await findDart(d);
  if (!dart) { blockers.push('no-dart'); }
  const source = await findScannerSource(d);
  if (!source) { blockers.push('no-source'); }
  if (!d.storagePath) { blockers.push('no-storage'); }
  if (!dart || !source || !d.storagePath) { return { ok: false, blockers, source }; }
  const cliDir = joinLike(d.storagePath, 'cli');
  // Work dirs live outside cli/ so cached-download discovery never lists them as version folders.
  const workDir = joinLike(d.storagePath, 'build-tmp', `${source.hash}-${d.randomSuffix()}`);
  const srcCopy = joinLike(workDir, 'src');
  return { ok: true, dart, source, out: builtExePath(d.storagePath, source.hash, d.platform), outDir: joinLike(cliDir, `${BUILT_PREFIX}${source.hash}`),
    cliDir, workDir, srcCopy, partialDir: joinLike(srcCopy, 'build'), relOut: relOutPath(d.platform) };
}

export interface BuildIo {
  /** Runs `exe args` in `cwd` without a shell; resolves with the exit code (the io kills the process on cancel). */
  exec(exe: string, args: string[], cwd: string): Promise<{ code: number; output: string }>;
  cancelled(): boolean;
  mkdir(p: string): Promise<void>;
  removeDir(p: string): Promise<void>;
  /** Atomic directory rename; rejects when the target already exists (another window finished first). */
  rename(from: string, to: string): Promise<void>;
  /** Recursive copy of the bundled source into the private work dir. */
  copyDir(from: string, to: string): Promise<void>;
  exists(p: string): Promise<boolean>;
  /** Progress text for the notification ('pub-get' then 'compile'). */
  step(s: 'pub-get' | 'compile'): void;
}

export type BuildResult =
  | { ok: true; exe: string; version: string }
  | { ok: false; reason: 'cancelled' | 'pub-get-failed' | 'compile-failed' | 'failed'; detail: string };

/** Last lines of tool output: enough to explain a failure in a notification without flooding it. */
const tail = (s: string, n = 6): string => s.trim().split(/\r?\n/).slice(-n).join('\n');

/**
 * Inputs of one build step. Bundled into an object because the positional form had 5 parameters (ESLint max-params is 4) and
 * several adjacent strings that were easy to swap by mistake.
 */
interface StepOptions {
  io: BuildIo;
  args: string[];
  cwd: string;
  dart: string;
  reason: 'pub-get-failed' | 'compile-failed';
}

/** One build step; undefined on success, otherwise the failure to report. */
async function step(o: StepOptions): Promise<BuildResult | undefined> {
  const { io, args, cwd, dart, reason } = o;
  const r = await io.exec(dart, args, cwd);
  if (io.cancelled()) { return { ok: false, reason: 'cancelled', detail: '' }; }
  return r.code === 0 ? undefined : { ok: false, reason, detail: tail(r.output) || `exit code ${r.code}` };
}

type OkPlan = Extract<BuildPlan, { ok: true }>;

/**
 * Move the compiled partial dir into place. If the final dir already exists (another window won the race), the existing build is
 * used and this one is discarded with the work dir; the final dir is never removed because its binary may be running.
 */
async function install(p: OkPlan, io: BuildIo): Promise<BuildResult> {
  const done: BuildResult = { ok: true, exe: p.out, version: p.source.version };
  if (await io.exists(p.out)) { return done; }
  await io.mkdir(p.cliDir);
  try {
    await io.rename(p.partialDir, p.outDir);
  } catch (e) {
    // Lost the race between the check and the rename: the winner's build is the same source hash, so it is equally valid.
    if (await io.exists(p.out)) { return done; }
    throw e;
  }
  return done;
}

/** Copy, `dart pub get`, `dart compile exe` into the copy's build dir, then install. */
async function buildInCopy(p: OkPlan, io: BuildIo): Promise<BuildResult> {
  await io.mkdir(p.workDir);
  await io.copyDir(p.source.dir, p.srcCopy);
  // A stale build/ shipped in the source must not be renamed into the cache next to the new exe.
  await io.removeDir(p.partialDir);
  await io.mkdir(p.partialDir);
  io.step('pub-get');
  // Call sites pass a named-field object (see StepOptions) so each value is labelled at the point of use.
  const got = await step({ io, args: ['pub', 'get'], cwd: p.srcCopy, dart: p.dart, reason: 'pub-get-failed' });
  if (got) { return got; }
  io.step('compile');
  const built = await step({ io, args: ['compile', 'exe', 'bin/saropa_scan.dart', '-o', p.relOut], cwd: p.srcCopy, dart: p.dart, reason: 'compile-failed' });
  return built ?? install(p, io);
}

/** Runs the build; every outcome removes this build's private work dir (never the shared final dir). */
export async function runBuild(p: OkPlan, io: BuildIo): Promise<BuildResult> {
  try {
    return await buildInCopy(p, io);
  } catch (e) {
    return { ok: false, reason: 'failed', detail: e instanceof Error ? e.message : String(e) };
  } finally {
    // Unique per build (random suffix), so this can never delete another window's in-progress build.
    await io.removeDir(p.workDir).catch(() => undefined);
  }
}
