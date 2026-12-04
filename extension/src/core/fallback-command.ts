/** Where the `dart run` fallback runs and what it launches, as the setup check needs it; scans use the same folder rules. */
import { readFileSync } from 'fs';
import { resolveRunCwd, validateCommand, validateScannerPath } from './spawn-safety';

/** Undefined on any fs error, so a missing or unreadable pubspec just means "no tool/scanner folder to run in". */
export const readPubspec = (p: string): string | undefined => { try { return readFileSync(p, 'utf8'); } catch { return undefined; } };

/** The two settings that shape the fallback, and the workspace folder it runs for. */
export interface FallbackSettings { command: string; scannerPath: string; root: string }

export type FallbackCommand = { ok: true; exe: string; args: string[]; cwd: string } | { ok: false; error: string };

/**
 * The fallback as exe, args and folder, before any Windows batch wrapping (the spawn layer does that). `launcher` is the dart
 * executable discovery resolved; it replaces a bare `dart`, which on Windows is a batch file.
 */
export function fallbackCommand(s: FallbackSettings, launcher: string | undefined): FallbackCommand {
  const v = validateCommand(s.command);
  if (!v.ok) { return { ok: false, error: v.error ?? 'invalid command' }; }
  const pathError = validateScannerPath(s.scannerPath);
  if (pathError) { return { ok: false, error: pathError }; }
  const exe = v.exe === 'dart' && launcher ? launcher : v.exe;
  return { ok: true, exe, args: v.args, cwd: resolveRunCwd(s.root, s.scannerPath, readPubspec) };
}
