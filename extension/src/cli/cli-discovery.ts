/**
 * Where the scanner CLI comes from, in priority order (pure; the filesystem and PATH are injected):
 *   1. `saropaUtils.cli.path` setting
 *   2. binary bundled in the (platform) VSIX: <extensionPath>/bin/<platform-arch>/saropa_scan[.exe]
 *   3. `saropa_scan` on PATH
 *   4. cached download in globalStorage: <storage>/cli/<version>/saropa_scan[.exe] (newest version wins)
 *   5. binary built from source earlier: <storage>/cli/built-<sourceHash>/saropa_scan[.exe] (`built`); keyed by a content hash of
 *      the source bundled with the extension, so a same-version source with different code never reuses another build
 *   6. build from source (trusted workspaces only; consent per source hash; reported as `build`, never run here; see cli-build.ts)
 *   7. on-demand download (needs the user's consent; reported as `download`, never run here)
 *   8. `dart run saropa_scan` via the legacy `saropaUtils.command` setting, with a warning
 * Build sits before download because the `scanner-v<ver>` release may not exist; a 404 there must never be the end of setup.
 */
import * as path from 'path';
import { compareVersions } from '../versions/semver';

export type CliSource = 'setting' | 'bundled' | 'path' | 'cached' | 'built' | 'build' | 'download' | 'dart-run';

/** Prefix of cache directories that hold a locally built scanner; kept apart from downloads so a stale build is never picked as `cached`. */
export const BUILT_PREFIX = 'built-';

export interface CliResolution {
  source: CliSource;
  /** Executable to spawn (absent for `download`, which has nothing to run yet). */
  exe?: string;
  /** Fixed leading args (only `dart-run` has any, from the command setting). */
  args: string[];
  /** Human-readable origin for the Report screen and status tooltip. */
  display: string;
  warning?: string;
}

export interface DiscoveryDeps {
  platform: string;
  arch: string;
  extensionPath: string;
  storagePath?: string;
  settingPath: string;
  /** True when `p` is an existing regular file (and, on POSIX, executable). */
  isFile(p: string): Promise<boolean>;
  listDir(p: string): Promise<string[]>;
  /** Absolute path of `name` on PATH, or undefined. */
  which(name: string): Promise<string | undefined>;
  /** The user declined the download prompt earlier (stored by the caller). */
  downloadDeclined: boolean;
  /** Command setting for the last resort (`dart run saropa_scan:saropa_scan`). */
  legacyCommand: string;
  /** Expected path of the binary built from the CURRENT source hash; absent when no source was found or the workspace is untrusted (optional so older callers keep working). */
  builtPath?: string;
  /** Dart and the scanner source are both present, so a build can be offered. */
  buildAvailable?: boolean;
  /** The user declined the build prompt, or a build already failed this session: skip straight to download. */
  buildDeclined?: boolean;
  /** Plain-language list of what makes a build impossible (e.g. "Dart SDK not found on PATH"), surfaced on the dart-run fallback. */
  buildBlocker?: string;
}

export const platformKey = (platform: string, arch: string): string => `${platform}-${arch}`;
/** Manifest asset key (`<os>-<arch>` with os in linux/macos/windows), per plans/scanner/RELEASE_PIPELINE.md. */
export const assetKey = (platform: string, arch: string): string => `${platform === 'darwin' ? 'macos' : platform === 'win32' ? 'windows' : platform}-${arch}`;
export const exeName = (platform: string): string => (platform === 'win32' ? 'saropa_scan.exe' : 'saropa_scan');

/**
 * True when `base` must be joined with Windows semantics. Decided from the base string alone (never the host OS) so injected
 * fixtures and real paths behave identically on every host:
 *  - UNC prefix (`\\server\share`) is always Windows.
 *  - A leading `/` is a POSIX root: a literal backslash there is a legal filename character, so it stays POSIX.
 *  - Otherwise a backslash (e.g. `C:\ext`, `ext\bin`) marks a Windows path.
 * A drive-letter base written only with forward slashes (`C:/ext`) has no backslash, so it keeps its own separators.
 */
export const isWin32Base = (base: string): boolean => base.startsWith('\\\\') || (!base.startsWith('/') && base.includes('\\'));

/**
 * Join using the separator style of `base` rather than the host OS (single source of truth for CLI/cache/download paths).
 * `path.join` on a Windows host rewrites posix bases ('/ext') to backslashes, so discovery results and the injected
 * `isFile`/`listDir` lookups differed by host. Empty parts are dropped explicitly (an empty base yields a relative join of
 * the rest) and trailing separators are normalized by the chosen path module.
 */
export const joinLike = (base: string, ...parts: string[]): string =>
  (isWin32Base(base) ? path.win32 : path.posix).join(base, ...parts.filter((p) => p !== ''));

/** Highest-versioned cache directory containing the binary, or undefined. */
async function cachedBinary(d: DiscoveryDeps): Promise<string | undefined> {
  if (!d.storagePath) { return undefined; }
  const root = joinLike(d.storagePath, 'cli');
  // Skip built-<hash> dirs: those belong to the `built` step, which only accepts the build of the current source hash.
  const versions = (await d.listDir(root)).filter((v) => !v.startsWith(BUILT_PREFIX)).sort((a, b) => compareVersions(b, a) ?? b.localeCompare(a));
  for (const v of versions) {
    const p = joinLike(root, v, exeName(d.platform));
    if (await d.isFile(p)) { return p; }
  }
  return undefined;
}

function splitLegacy(cmd: string): { exe: string; args: string[] } {
  const [exe, ...args] = cmd.trim().split(/\s+/);
  return { exe: exe || 'dart', args };
}

/**
 * `dart` on Windows is `dart.bat` under Flutter, which cannot be spawned without a shell. Prefer a real `dart.exe` on PATH, then the
 * one Flutter ships in `bin\\cache\\dart-sdk\\bin`; only if neither exists return the `.bat` (the spawn layer wraps it via cmd.exe
 * with a validated command line). Other platforms and non-`dart` launchers are returned unchanged.
 */
export async function resolveDartLauncher(d: Pick<DiscoveryDeps, 'platform' | 'which' | 'isFile'>, exe: string): Promise<string> {
  if (d.platform !== 'win32' || exe.toLowerCase() !== 'dart') { return exe; }
  const direct = await d.which('dart.exe');
  if (direct) { return direct; }
  const bat = await d.which('dart.bat');
  if (!bat) { return 'dart.exe'; }
  const sdk = path.win32.join(path.win32.dirname(bat), 'cache', 'dart-sdk', 'bin', 'dart.exe');
  return (await d.isFile(sdk)) ? sdk : bat;
}

export async function discoverCli(d: DiscoveryDeps): Promise<CliResolution> {
  const setting = d.settingPath.trim();
  if (setting) {
    // An explicit choice is never silently replaced: if it is wrong, say so instead of falling through.
    return await d.isFile(setting)
      ? { source: 'setting', exe: setting, args: [], display: `saropaUtils.cli.path (${setting})` }
      : { source: 'setting', exe: setting, args: [], display: `saropaUtils.cli.path (${setting})`, warning: `saropaUtils.cli.path does not point to a file: ${setting}` };
  }
  const bundled = joinLike(d.extensionPath, 'bin', platformKey(d.platform, d.arch), exeName(d.platform));
  if (await d.isFile(bundled)) { return { source: 'bundled', exe: bundled, args: [], display: `bundled with the extension (${platformKey(d.platform, d.arch)})` }; }
  const onPath = await d.which(exeName(d.platform));
  if (onPath) { return { source: 'path', exe: onPath, args: [], display: `on PATH (${onPath})` }; }
  const cached = await cachedBinary(d);
  if (cached) { return { source: 'cached', exe: cached, args: [], display: `downloaded copy (${cached})` }; }
  // A build of the current source hash is reused as-is; any source change has a different hash and path, which forces a rebuild.
  if (d.builtPath && await d.isFile(d.builtPath)) { return { source: 'built', exe: d.builtPath, args: [], display: `built from source (${d.builtPath})` }; }
  if (d.buildAvailable && !d.buildDeclined) { return { source: 'build', args: [], display: 'not installed: can be built from source' }; }
  if (!d.downloadDeclined) { return { source: 'download', args: [], display: 'not installed: a download is available' }; }
  const legacy = splitLegacy(d.legacyCommand);
  // Name exactly what blocks self-setup when known, so the fallback's failure is explainable without reading settings docs.
  const warning = d.buildBlocker
    ? `Scanner setup is not possible (${d.buildBlocker}); using the slow Dart fallback.`
    : 'Using the slow Dart fallback; install the bundled/downloaded scanner or set saropaUtils.cli.path.';
  return { source: 'dart-run', exe: await resolveDartLauncher(d, legacy.exe), args: legacy.args, display: `\`${d.legacyCommand}\` (Dart source fallback)`, warning };
}
