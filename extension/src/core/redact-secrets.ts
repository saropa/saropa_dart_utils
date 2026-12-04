/**
 * Removing obvious secrets from tool output (pure): private keys, tokens with a recognizable shape, credentials in URLs and
 * headers, and `key=value` pairs whose key names a credential. A secret with none of these marks is not recognized.
 */

const HIDDEN = '<redacted>';

/** Token formats that identify themselves by prefix, plus JSON Web Tokens. */
const KNOWN_TOKEN = /\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_\w{20,}|glpat-[\w-]{20,}|npm_[A-Za-z0-9]{30,}|AKIA[0-9A-Z]{16}|AIza[\w-]{35}|xox[abposr]-[A-Za-z0-9-]{10,}|sk-[\w-]{20,}|eyJ[\w-]{5,}\.[\w-]{5,}\.[\w-]{5,})/g;

/** A flag that takes a credential as the next word. The `=` spelling is covered by PAIR. */
const FLAG = '--(?:password|passwd|token|secret|api-key|access-token)\\s+';

/** Rules whose first group, when there is one, is kept in front of the replacement. Applied in order. */
const RULES: ReadonlyArray<readonly [RegExp, string]> = [
  // A key block cut off before its END line is removed to the end of the text rather than left half visible.
  [/-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|$)/g, HIDDEN],
  [KNOWN_TOKEN, HIDDEN],
  // The whole user part of a URL: a token is often given as the user name, without a password.
  // The scheme length is capped so a long dotted run cannot make the search quadratic.
  [/\b([a-z][a-z0-9+.-]{0,30}:\/\/)[^\s/?#"'`]+@/gi, `$1${HIDDEN}@`],
  // The lookahead keeps a second pass from consuming the text after an earlier replacement.
  [/\b(authorization["']?\s*[:=]\s*["']?)(?!<redacted>)(?:(?:bearer|basic|token|apikey)\s+)?[^\s"',;]+/gi, `$1${HIDDEN}`],
  // A digit is required, so prose such as "bearer authentication" stays.
  [/\b(bearer\s+)(?=[\w.~+/=-]*\d)[\w.~+/=-]{12,}/gi, `$1${HIDDEN}`],
  // A bare value; one starting with `-` is the next flag.
  [new RegExp(`(${FLAG})(?!<redacted>|-)[^\\s"']+`, 'gi'), `$1${HIDDEN}`],
  // Quoted values, spaces and escaped quotes included. Only the inside is replaced, so the quotes stay and a value whose
  // closing quote was cut off is still hidden to the end of the line.
  [new RegExp(`(${FLAG}")(?:\\\\.|[^"\\\\\\n])+`, 'gi'), `$1${HIDDEN}`],
  [new RegExp(`(${FLAG}')[^'\\n]+`, 'gi'), `$1${HIDDEN}`],
];

/** A key ending in a credential word, `=` or `:`, then a quoted or bare value. A value starting with `=` is a comparison. */
const PAIR = /(?<![\w.-])([\w.-]*(?:password|passwd|passphrase|pwd|secret|token|api[_-]?key|access[_-]?key|secret[_-]?key|private[_-]?key|credentials?))(["']?)(\s*[=:]\s*)("(?:\\.|[^"\\\n])*"|'[^'\n]*'|[^\s"'&;,=][^\s"'&;,]*)/gi;

/** The groups of one PAIR match. `quote` closes a quoted key, as in JSON. */
interface Pair { key: string; quote: string; separator: string }

/**
 * True for pairs that look like a credential but are not: the shell's working directory, and compiler or YAML messages such as
 * `Unexpected token: ...`, where a bare unquoted word is followed by a colon.
 */
function harmless(p: Pair): boolean {
  if (p.key === 'PWD' || p.key === 'OLDPWD') { return true; }
  return !p.quote && !p.separator.includes('=') && /^(?:token|pwd)$/i.test(p.key);
}

/** Keeps the key and any quotes around the value, so the shape of the line stays readable. */
function hidePair(match: string, p: Pair, value: string): string {
  if (harmless(p)) { return match; }
  const wrap = /^["']/.test(value) ? value[0] : '';
  return `${p.key}${p.quote}${p.separator}${wrap}${HIDDEN}${wrap}`;
}

/** Applying it twice gives the same text, which the diagnostics formatter relies on. */
export function redactSecrets(text: string): string {
  const out = RULES.reduce((s, [re, to]) => s.replace(re, to), text);
  // `replace` passes the match and then each group, in the order they appear in PAIR.
  return out.replace(PAIR, (...m: string[]) => hidePair(m[0], { key: m[1], quote: m[2], separator: m[3] }, m[4]));
}
