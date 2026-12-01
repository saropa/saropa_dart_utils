/** Public data shapes for version sync, plus the one-line status text (pure). */
import { UTILS_PACKAGE } from './pubspec-parse';
import { compareVersions, isOlder, maxVersion } from './semver';

export interface ProjectUtilsInfo {
  /** Workspace-relative path of the pubspec.yaml (forward slashes). */
  readonly pubspec: string;
  readonly name?: string;
  readonly hasFlutter: boolean;
  /** A pub workspace / melos root that lists member packages; never offered `pub add`. */
  readonly aggregator: boolean;
  /** Declared in the pubspec or present in the lockfile. */
  readonly installed: boolean;
  readonly section?: 'dependencies' | 'dev_dependencies' | 'dependency_overrides';
  readonly source?: 'hosted' | 'path' | 'git' | 'unknown' | string;
  readonly constraint?: string;
  /** Version in pubspec.lock; undefined when there is no lockfile or the package is not locked. */
  readonly resolved?: string;
  readonly overridden: boolean;
}

export interface UtilsVersionInfo {
  readonly projects: readonly ProjectUtilsInfo[];
  /** The saropa_dart_utils version the scanner catalog was built for (`saropa_scan doctor`), when known. */
  readonly catalogTarget?: string;
  /** Latest on pub.dev; only ever set when `saropaUtils.versionCheck.pubDev` is on and a cached or fresh lookup exists. */
  readonly latest?: string;
  /** Oldest resolved version among projects that use it (hosted/git/path alike), when any. */
  readonly installedVersion?: string;
}

export const emptyVersionInfo = (): UtilsVersionInfo => ({ projects: [] });

/** The oldest resolved version across projects (the one that limits what findings may suggest). */
export function oldestResolved(projects: readonly ProjectUtilsInfo[]): string | undefined {
  let oldest: string | undefined;
  for (const p of projects) {
    if (p.resolved && (!oldest || isOlder(p.resolved, oldest))) { oldest = p.resolved; }
  }
  return oldest;
}

/** `saropa_dart_utils 2.0.0 (catalog built for 2.0.0)`, or `not a dependency` / `not locked` variants. */
export function formatVersionLine(info: UtilsVersionInfo): string {
  const catalog = info.catalogTarget ? ` (catalog built for ${info.catalogTarget})` : ' (catalog version unknown)';
  const users = info.projects.filter((p) => p.installed);
  if (users.length === 0) { return `${UTILS_PACKAGE} not a dependency${catalog}`; }
  const v = info.installedVersion ?? oldestResolved(users);
  const more = users.length > 1 ? ` in ${users.length} packages` : '';
  const src = users.length === 1 && users[0].source && users[0].source !== 'hosted' ? ` [${users[0].source}]` : '';
  return `${UTILS_PACKAGE} ${v ?? 'version not locked (run pub get)'}${src}${more}${catalog}`;
}

/** Does a finding that needs `min` work with what is installed? Unknown on either side counts as fine. */
export function needsUpgradeFor(min: string | undefined, installed: string | undefined): boolean {
  return !!min && !!installed && compareVersions(installed, min) === -1;
}

export { maxVersion };
