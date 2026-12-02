/**
 * Self-setup: build the scanner from its Dart source when no binary is bundled, on PATH, cached or downloadable (pure; fs and
 * process execution are injected). Exists because the `scanner-v<ver>` GitHub release may not be published, and `dart run` from a
 * workspace without the package fails with "Could not find package saropa_scan"; users must never have to edit settings or run
 * commands to get a working scanner.
 *
 * Source lookup order: <extensionPath>/scanner-src (shipped with the extension) then <workspaceRoot>/tool/scanner for each root.
 * Output: <storage>/cli/built-<sourceVersion>/saropa_scan[.exe]; a new source version has a new path, so it is rebuilt exactly once.
 */
import { BUILT_PREFIX, DiscoveryDeps, exeName, joinLike, resolveDartLauncher } from './cli-discovery';

/** What makes a build impossible; mapped to plain-language text by the vscode layer (cli-setup-messages.ts). */
export type BuildBlocker = 'no-dart' | 'no-source' | 'no-storage';

export interface ScannerSource { dir: string; version: string }

export interface BuildProbeDeps extends Pick<DiscoveryDeps, 'platform' | 'which' | 'isFile'> {
  extensionPath: string;
  storagePath?: string;
  workspaceRoots: string[];
  /** True when `p` is an existing regular file (no executable check: pubspec.yaml and .dart files are plain text). */
  exists(p: string): Promise<boolean>;
  /** File contents, or undefined when missing/unreadable. */
  readText(p: string): Promise<string | undefined>;
}

export type BuildPlan =
  | { ok: true; dart: string; source: ScannerSource; out: string; outDir: string; partialDir: string }
  | { ok: false; blockers: BuildBlocker[]; source?: ScannerSource };

/** Version string safe to use as a directory name; anything else (quotes, slashes, `..`) is refused rather than sanitized. */
const SAFE_VERSION = /^[0-9A-Za-z][0-9A-Za-z.+-]*$/;

/** `version:` from a pubspec, only when the package is saropa_scan (never build an unrelated tool/scanner folder). */
export function parseScannerPubspec(text: string): string | undefined {
  if (!/^name:\s*['"]?saropa_scan['"]?\s*(#.*)?$/m.test(text)) { return undefined; }
  const v = /^version:\s*['"]?([^\s'"#]+)/m.exec(text)?.[1];
  // `..` passes the character class but would escape the cli folder in built-<v>, so it is rejected explicitly.
  return v && SAFE_VERSION.test(v) && !v.includes('..') ? v : undefined;
}

/** First candidate folder with a saropa_scan pubspec and bin/saropa_scan.dart; bundled source wins so it matches the extension. */
export async function findScannerSource(d: BuildProbeDeps): Promise<ScannerSource | undefined> {
  const candidates = [joinLike(d.extensionPath, 'scanner-src'), ...d.workspaceRoots.map((r) => joinLike(r, 'tool', 'scanner'))];
  for (const dir of candidates) {
    const text = await d.readText(joinLike(dir, 'pubspec.yaml'));
    const version = text === undefined ? undefined : parseScannerPubspec(text);
    // The entry point must exist too, or `dart compile exe` would fail after a slow `pub get`.
    if (version && await d.exists(joinLike(dir, 'bin', 'saropa_scan.dart'))) { return { dir, version }; }
  }
  return undefined;
}

/** Absolute dart launcher, or undefined. On Windows resolveDartLauncher returns the bare 'dart.exe' only when nothing was found. */
export async function findDart(d: Pick<DiscoveryDeps, 'platform' | 'which' | 'isFile'>): Promise<string | undefined> {
  if (d.platform !== 'win32') { return d.which('dart'); }
  const exe = await resolveDartLauncher(d, 'dart');
  return exe === 'dart.exe' ? undefined : exe;
}

/** Path discovery checks for the build of `version` (single source of truth shared with planBuild). */
export const builtExePath = (storagePath: string, version: string, platform: string): string =>
  joinLike(storagePath, 'cli', `${BUILT_PREFIX}${version}`, exeName(platform));

/** Decide whether a build is possible and where it goes; lists EVERY blocker so the message can say exactly what is missing. */
export async function planBuild(d: BuildProbeDeps): Promise<BuildPlan> {
  const blockers: BuildBlocker[] = [];
  const dart = await findDart(d);
  if (!dart) { blockers.push('no-dart'); }
  const source = await findScannerSource(d);
  if (!source) { blockers.push('no-source'); }
  if (!d.storagePath) { blockers.push('no-storage'); }
  if (!dart || !source || !d.storagePath) { return { ok: false, blockers, source }; }
  const out = builtExePath(d.storagePath, source.version, d.platform);
  const outDir = joinLike(d.storagePath, 'cli', `${BUILT_PREFIX}${source.version}`);
  // Compile into a sibling `.partial` dir and rename at the end: a cancelled or crashed build never leaves a half-written exe at `out`.
  return { ok: true, dart, source, out, outDir, partialDir: `${outDir}.partial` };
}

export interface BuildIo {
  /** Runs `exe args` in `cwd` without a shell; resolves with the exit code (the io kills the process on cancel). */
  exec(exe: string, args: string[], cwd: string): Promise<{ code: number; output: string }>;
  cancelled(): boolean;
  mkdir(p: string): Promise<void>;
  removeDir(p: string): Promise<void>;
  rename(from: string, to: string): Promise<void>;
  /** Progress text for the notification ('pub-get' then 'compile'). */
  step(s: 'pub-get' | 'compile'): void;
}

export type BuildResult =
  | { ok: true; exe: string; version: string }
  | { ok: false; reason: 'cancelled' | 'pub-get-failed' | 'compile-failed' | 'failed'; detail: string };

/** Last lines of tool output: enough to explain a failure in a notification without flooding it. */
const tail = (s: string, n = 6): string => s.trim().split(/\r?\n/).slice(-n).join('\n');

/** One build step; undefined on success, otherwise the failure to report. */
async function step(io: BuildIo, args: string[], cwd: string, dart: string, reason: 'pub-get-failed' | 'compile-failed'): Promise<BuildResult | undefined> {
  const r = await io.exec(dart, args, cwd);
  if (io.cancelled()) { return { ok: false, reason: 'cancelled', detail: '' }; }
  return r.code === 0 ? undefined : { ok: false, reason, detail: tail(r.output) || `exit code ${r.code}` };
}

/** `dart pub get` then `dart compile exe` into the partial dir, then atomically move it into place. Cleans up on every failure. */
export async function runBuild(p: Extract<BuildPlan, { ok: true }>, io: BuildIo): Promise<BuildResult> {
  const partialExe = joinLike(p.partialDir, p.out.slice(p.outDir.length + 1));
  try {
    await io.removeDir(p.partialDir);
    await io.mkdir(p.partialDir);
    io.step('pub-get');
    const got = await step(io, ['pub', 'get'], p.source.dir, p.dart, 'pub-get-failed');
    if (got) { await io.removeDir(p.partialDir); return got; }
    io.step('compile');
    const built = await step(io, ['compile', 'exe', 'bin/saropa_scan.dart', '-o', partialExe], p.source.dir, p.dart, 'compile-failed');
    if (built) { await io.removeDir(p.partialDir); return built; }
    // Replace any older build of the same version (e.g. an interrupted earlier attempt) before the rename.
    await io.removeDir(p.outDir);
    await io.rename(p.partialDir, p.outDir);
    return { ok: true, exe: p.out, version: p.source.version };
  } catch (e) {
    await io.removeDir(p.partialDir).catch(() => undefined);
    return { ok: false, reason: 'failed', detail: e instanceof Error ? e.message : String(e) };
  }
}
