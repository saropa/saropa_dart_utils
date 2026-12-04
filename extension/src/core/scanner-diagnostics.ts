/**
 * The text behind "Copy Diagnostics" (pure). It is meant for a bug report, so its labels stay in English, and the user's home
 * directory, account name and recognizable secrets are replaced before it reaches the clipboard.
 */
import { Home, redactHome } from './redact-paths';
import { redactSecrets } from './redact-secrets';
import { redactUsers } from './redact-user';

export { redactHome };
export type { Home };

export interface DiagnosticsFacts {
  extensionVersion: string;
  /** Platform, OS release and architecture. */
  os: string;
  /** Where the scanner comes from (discovery source and description). */
  scannerSource: string;
  scannerVersion: string;
  /** Text of the warning the button was on, when known. */
  warning?: string;
  /** The failure that raised the warning, when known; the fresh doctor run below may no longer show it. */
  failure?: string;
  /** Output of a doctor run made for this report, or why there is none. */
  doctor: string;
}

/** Cap per free-text section: enough for a long Dart stack, small enough to paste into an issue. */
const MAX_SECTION = 20_000;

/**
 * Everything that must not reach the clipboard. The order matters: the home directory first, because a secret value ends at a
 * space and would otherwise swallow half of a home such as `/home/Jane Doe`; account names last, on what is left.
 */
export const redact = (text: string, home: Home): string => redactUsers(redactSecrets(redactHome(text, home)), home);

const clip = (s: string): string => (s.length > MAX_SECTION ? `${s.slice(0, MAX_SECTION)}\n(truncated)` : s);

/** One block of free text under its label; absent facts leave no empty heading. Redacted before clipping, so a cut cannot split a path. */
const section = (label: string, body: string | undefined, home: Home): string[] =>
  (body ? [`${label}:`, clip(redact(body.trim(), home))] : []);

/** The finished text is redacted as a whole too, so no single-line field can be forgotten. */
export function formatDiagnostics(f: DiagnosticsFacts, home: Home): string {
  const lines = [
    'Saropa Utils scanner diagnostics',
    `extension version: ${f.extensionVersion}`,
    `os: ${f.os}`,
    `scanner source: ${f.scannerSource}`,
    `scanner version: ${f.scannerVersion}`,
    ...section('warning', f.warning, home),
    ...section('reported failure', f.failure, home),
    ...section('doctor', f.doctor, home),
  ];
  return redact(lines.join('\n'), home);
}
