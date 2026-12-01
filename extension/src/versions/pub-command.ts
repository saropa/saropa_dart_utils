/** Builds the exact pub commands the nudge runs (pure). Always an argv, never a shell string, so nothing is interpolated. */
import { UtilsDependency, UTILS_PACKAGE } from './pubspec-parse';
import { constraintAllows } from './semver';

export interface PubCommand { executable: 'dart' | 'flutter'; args: string[] }

/** `flutter pub` for packages that depend on the Flutter SDK, `dart pub` otherwise. */
export const pubExecutable = (hasFlutter: boolean): 'dart' | 'flutter' => (hasFlutter ? 'flutter' : 'dart');

export function buildAddCommand(hasFlutter: boolean): PubCommand {
  return { executable: pubExecutable(hasFlutter), args: ['pub', 'add', UTILS_PACKAGE] };
}

/**
 * `pub upgrade saropa_dart_utils` when the existing constraint admits `target`; otherwise
 * `pub upgrade --major-versions saropa_dart_utils`, which also widens the constraint in pubspec.yaml.
 */
export function buildUpgradeCommand(hasFlutter: boolean, dep: UtilsDependency | undefined, target?: string): PubCommand {
  const allows = target ? constraintAllows(dep?.constraint, target) : true;
  const args = allows === false ? ['pub', 'upgrade', '--major-versions', UTILS_PACKAGE] : ['pub', 'upgrade', UTILS_PACKAGE];
  return { executable: pubExecutable(hasFlutter), args };
}

/** The command as shown to the user in the confirmation and the terminal title. */
export const formatCommand = (c: PubCommand): string => [c.executable, ...c.args].join(' ');
