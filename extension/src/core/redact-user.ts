/** Removing the bare account name from text, outside the home directory too (pure). */
import { Home, NAME_CHAR, NAME_ENDS, SEPARATOR, namePattern, shortNamePattern, unicodeForms } from './redact-paths';

/** Account names that are also ordinary words in paths and tool output: replacing them would destroy the report, and names nobody. */
const COMMON = new Set(['admin', 'administrator', 'app', 'bin', 'build', 'builder', 'ci', 'code', 'dart', 'data', 'default', 'dev',
  'developer', 'doctor', 'docker', 'file', 'flutter', 'git', 'guest', 'home', 'lib', 'local', 'main', 'node', 'opt', 'owner',
  'public', 'root', 'runner', 'saropa', 'scanner', 'src', 'system', 'test', 'tmp', 'tools', 'ubuntu', 'user', 'users', 'usr',
  'vagrant', 'var', 'version', 'vscode', 'will', 'work']);

/** Shorter names are left alone everywhere: two letters match far too much. */
const MIN_SEGMENT = 3;
/** From this length a name is also replaced as a word on its own; shorter ones only as a whole path segment. */
const MIN_WORD = 4;

/** Where a word may start: after anything that is not part of a name, or after an encoded separator, space or `@`. */
const WORD_STARTS = `(?:(?<!${NAME_CHAR})|(?<=%(?:2[Ff]|5[Cc]|20|40)))`;

/** The patterns for one spelling of a name: the name itself and, in a Windows path, its short form. */
function patterns(name: string, platform: string): string[] {
  const starts = name.length >= MIN_WORD ? WORD_STARTS : `(?<=${SEPARATOR})`;
  const own = `${starts}${namePattern(name, platform !== 'linux')}${NAME_ENDS}`;
  const short = platform === 'win32' ? shortNamePattern(name) : undefined;
  return short ? [own, `(?<=${SEPARATOR})${short}${NAME_ENDS}`] : [own];
}

/** Names worth replacing, in every Unicode form, longest first so a name containing another is replaced whole. */
function candidates(users: string[]): string[] {
  const usable = users.filter((u) => u.length >= MIN_SEGMENT && !COMMON.has(u.toLowerCase()));
  return [...new Set(usable.flatMap(unicodeForms))].sort((a, b) => b.length - a.length);
}

/** Replaces the account names with `<user>`. Meant to run after the home directory became `~`. */
export function redactUsers(text: string, home: Home): string {
  const all = candidates(home.users ?? []).flatMap((u) => patterns(u, home.platform));
  const flags = home.platform === 'linux' ? 'gu' : 'giu';
  return all.reduce((out, p) => out.replace(new RegExp(p, flags), '<user>'), text);
}
