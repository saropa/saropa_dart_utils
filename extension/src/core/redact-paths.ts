/**
 * Finding a home directory in tool output (pure). Output spells one directory many ways: either slash, percent-encoded, composed
 * or decomposed accents, a Windows 8.3 short name, or the target of a link. Every spelling becomes `~`.
 */

/**
 * What redaction needs to know about the user. `dir` is the home directory; `platform` decides whether letter case matters.
 * `aliases` are other spellings of the same home (link target, short form) and `users` the account names. Passed in rather than
 * read here, so the text can be built and tested for any platform.
 */
export interface Home { dir: string; platform: string; aliases?: string[]; users?: string[] }

/** A path separator as tool output writes it: either slash, plain or URL-encoded (hex digits in either case). */
export const SEPARATOR = '(?:[\\\\/]|%2[Ff]|%5[Cc])';
/** A character that continues a name, combining marks included: a decomposed accent must not end a match early. */
export const NAME_CHAR = '[\\p{L}\\p{M}\\p{N}_-]';
/** The match must not be the start of a longer sibling name; a full stop that ends a sentence is not part of a name. */
export const NAME_ENDS = `(?!${NAME_CHAR}|\\.[\\p{L}\\p{N}_])`;

/**
 * What may stand right before a home path: no name character (so HOME=/root leaves `/srv/app/root/lib` alone), unless it
 * only ends an encoded punctuation byte, a JSON or terminal escape, or the host of a URL (`file://localhost/home/x`).
 * The host length is capped (a DNS name is shorter) so a long unbroken run cannot make the search quadratic.
 */
const BOUNDARY = '(?:(?<![\\p{L}\\p{M}\\p{N}_.~-])|(?<=%(?:2[0-9ACFacf]|3[A-Fa-f]|5[BbCc])|\\\\[nrt]|\\x1b\\[[0-9;]{0,16}m|:\\/\\/[^\\s\\/\\\\%"\']{0,255}))';

const escapeRegex = (s: string): string => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

/** One byte percent-encoded, matching either case of its hex digits: that case is the encoder's choice, not part of the name. */
const percentByte = (b: number): string => `%${b.toString(16).padStart(2, '0').replace(/[a-f]/g, (d) => `[${d}${d.toUpperCase()}]`)}`;

/** Every UTF-8 byte of `s` percent-encoded, as file URIs write characters outside plain ASCII (`é` is `%C3%A9`). */
const percentEncoded = (s: string): string => Array.from(Buffer.from(s, 'utf8'), percentByte).join('');

/**
 * One character of a name, literal or percent-encoded. ASCII letters and digits are never encoded by URI writers.
 * With `anyCase`, the encoded forms of both letter cases are accepted: the regex `i` flag cannot see through the encoding.
 */
function charPattern(ch: string, anyCase: boolean): string {
  if (/^[A-Za-z0-9]$/.test(ch)) { return ch; }
  const spellings = anyCase ? [ch, ch.toLowerCase(), ch.toUpperCase()] : [ch];
  return `(?:${[escapeRegex(ch), ...new Set(spellings.map(percentEncoded))].join('|')})`;
}

/** By code point, so a character outside the basic plane is encoded as one UTF-8 sequence rather than two broken halves. */
export const namePattern = (name: string, anyCase: boolean): string => Array.from(name, (ch) => charPattern(ch, anyCase)).join('');

/** Composed and decomposed forms: macOS file APIs and tools disagree about which one a name is written in. */
export const unicodeForms = (s: string): string[] => [...new Set([s, s.normalize('NFC'), s.normalize('NFD')])];

/** Drops what 8.3 names drop (spaces, dots) and replaces what they cannot hold. */
const shortChars = (s: string): string => s.replace(/[ .]/g, '').replace(/[+,;=[\]]/g, '_');

/** True when Windows has to invent a short name: the long one does not fit the 8.3 shape. */
const needsShortName = (base: string, ext: string): boolean => base.length > 8 || ext.length > 3 || /[ .+,;=[\]]/.test(base + ext);

/**
 * The 8.3 short form Windows derives from `name` (`Jane Doe` is `JANEDO~1`), as a pattern, or undefined when the name needs none.
 * The number, and the hashed form used after several collisions, are chosen by the file system, so any is accepted. A non-ASCII
 * stem depends on the system code page and is not derived.
 */
export function shortNamePattern(name: string): string | undefined {
  const dot = name.lastIndexOf('.');
  const [base, ext] = dot > 0 ? [name.slice(0, dot), name.slice(dot + 1)] : [name, ''];
  const stem = shortChars(base).slice(0, 6);
  if (!needsShortName(base, ext) || !/^[\x21-\x7e]+$/.test(stem)) { return undefined; }
  const tail = ext ? `\\.${escapeRegex(shortChars(ext).slice(0, 3))}` : '';
  return `(?:${escapeRegex(stem)}|${escapeRegex(stem.slice(0, 2))}[0-9A-F]{4})~[0-9]+${tail}`;
}

/** `C:` also appears URL-encoded (`c%3A`) and, from POSIX-style shells on Windows, as `/c`. */
function segmentPattern(segment: string, index: number, platform: string): string {
  const drive = index === 0 ? /^([A-Za-z]):$/.exec(segment)?.[1] : undefined;
  return drive ? `(?:${drive}(?::|%3[Aa])|/${drive})` : namePattern(segment, platform !== 'linux');
}

/** The last segment is the account's own folder, the one that may also appear under its short name. */
function lastPattern(segment: string, index: number, platform: string): string {
  const long = segmentPattern(segment, index, platform);
  const short = platform === 'win32' ? shortNamePattern(segment) : undefined;
  return short ? `(?:${long}|${short})` : long;
}

/** The regex for one spelling of a home, or undefined for one so short (empty, a root, a bare drive) that it matches everything. */
function homePattern(dir: string, platform: string): RegExp | undefined {
  const parts = dir.split(/[\\/]+/).filter((p) => p !== '');
  if (parts.length === 0 || (parts.length === 1 && /^[A-Za-z]:$/.test(parts[0]))) { return undefined; }
  // Exactly one leading separator, so the slashes of `file://` survive; between segments, doubled backslashes are common.
  const lead = /^[\\/]/.test(dir) ? SEPARATOR : '';
  const body = parts.map((p, i) => (i === parts.length - 1 ? lastPattern : segmentPattern)(p, i, platform)).join(`${SEPARATOR}+`);
  // Windows and macOS file systems ignore case by default, so tools print either spelling.
  // Looked for first, so the costlier look-behind of BOUNDARY runs only where a match could begin.
  const first = lead || segmentPattern(parts[0], 0, platform);
  return new RegExp(`(?=${first})${BOUNDARY}${lead}${body}${NAME_ENDS}`, platform === 'linux' ? 'gu' : 'giu');
}

/**
 * Replaces every spelling of the home directory with `~`. A longer sibling name (`/home/bobby` for home `/home/bob`) is left
 * alone. Longest spelling first: a link target such as `/data/home/bob` contains the shorter `/home/bob`, which would otherwise
 * be replaced inside it and leave `/data` glued to the `~`.
 */
export function redactHome(text: string, home: Home): string {
  const dirs = [home.dir, ...(home.aliases ?? [])].flatMap(unicodeForms);
  return [...new Set(dirs)].sort((a, b) => b.length - a.length).reduce((out, dir) => {
    const re = homePattern(dir, home.platform);
    return re ? out.replace(re, '~') : out;
  }, text);
}
