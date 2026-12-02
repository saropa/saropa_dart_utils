/** Validation of the user-configured scanner command and safe spawn planning. Pure (no vscode); never uses a shell. */
import * as path from 'path';
import { splitCommand } from './cli';

export interface SpawnPlan { ok: boolean; exe: string; args: string[]; error?: string; display: string; verbatim?: boolean }

/** Characters refused in the command setting even though no shell is used (injection-looking input is never legitimate). */
const DIRECT_META = /[;&|<>`$*?\n\r\0]/;
/** Everything cmd.exe would interpret (plus the quote we add ourselves): the strict set for the `.bat`/`.cmd` path, where a shell is involved. */
const SHELL_META = /[;&|<>`$(){}^%!*?"'\n\r\0]/;
/** Identifier-ish tokens only: letters, digits, `_ - . : \ / space` and `~` (8.3 names). */
const BATCH_SAFE = /^[A-Za-z0-9_\-.:\\/ ~]+$/;
const isBatch = (exe: string): boolean => /\.(cmd|bat)$/i.test(exe);

/** Quote for display only (never for execution). */
export function formatCommandLine(exe: string, args: string[]): string {
  const q = (s: string): string => (/[\s"']/.test(s) || s === '' ? JSON.stringify(s) : s);
  return [exe, ...args].map(q).join(' ');
}

/** Parse + validate `saropaUtils.command`; the result is exe + args array, to be spawned with shell:false. */
export function validateCommand(command: string, platform: string = process.platform): { ok: boolean; exe: string; args: string[]; error?: string } {
  const fail = (error: string): { ok: false; exe: string; args: string[]; error: string } => ({ ok: false, exe: '', args: [], error });
  if (typeof command !== 'string' || command.trim() === '') { return fail('saropaUtils.command is empty'); }
  if (command.length > 1000) { return fail('saropaUtils.command is too long'); }
  if (/[\0\r\n]/.test(command)) { return fail('saropaUtils.command must be a single line without control characters'); }
  const [exe, ...args] = splitCommand(command);
  if (!exe) { return fail('saropaUtils.command is empty'); }
  // `(x86)`, `%`, `!`, `^`, `{}` are legal in paths and inert without a shell, so only a .bat/.cmd launcher (cmd.exe) gets the strict set.
  const shell = platform === 'win32' && isBatch(exe);
  const meta = shell ? SHELL_META : DIRECT_META;
  if (meta.test(exe)) { return fail(`saropaUtils.command: executable contains shell metacharacters: ${exe}`); }
  for (const a of args) {
    if (meta.test(a)) { return fail(`saropaUtils.command: argument contains shell metacharacters: ${a}`); }
  }
  if (shell && ![exe, ...args].every((t) => BATCH_SAFE.test(t))) {
    return fail('saropaUtils.command: a .cmd/.bat launcher and its arguments may only contain letters, digits and _ - . : \\ / space; point it at an .exe such as dart.exe');
  }
  return { ok: true, exe, args };
}

/**
 * A `.bat`/`.cmd` cannot be spawned without a shell, so on Windows run it as `cmd.exe /d /s /c "<line>"` with a verbatim command
 * line. Every token is re-validated against a strict allowlist here and quoted by us; none can contain a quote or shell metacharacter.
 * Other launchers pass through unchanged.
 */
export function wrapBatchLauncher(exe: string, args: string[], platform: string = process.platform): { ok: boolean; exe: string; args: string[]; verbatim: boolean; error?: string } {
  if (platform !== 'win32' || !isBatch(exe)) { return { ok: true, exe, args, verbatim: false }; }
  if (![exe, ...args].every((t) => BATCH_SAFE.test(t) && !SHELL_META.test(t))) {
    return { ok: false, exe: '', args: [], verbatim: false, error: `Refused to run ${exe} through cmd.exe: unsafe characters in the command line` };
  }
  const line = [exe, ...args].map((t) => `"${t}"`).join(' ');
  return { ok: true, exe: 'cmd.exe', args: ['/d', '/s', '/c', `"${line}"`], verbatim: true };
}

/** Full plan: validated command plus the fixed CLI args, with the exact command line for logs and error messages. */
export function planSpawn(command: string, cliArgs: string[], platform: string = process.platform): SpawnPlan {
  const v = validateCommand(command, platform);
  if (!v.ok) { return { ok: false, exe: '', args: [], error: v.error, display: '' }; }
  const args = [...v.args, ...cliArgs];
  const w = wrapBatchLauncher(v.exe, args, platform);
  if (!w.ok) { return { ok: false, exe: '', args: [], error: w.error, display: '' }; }
  return { ok: true, exe: w.exe, args: w.args, verbatim: w.verbatim, display: formatCommandLine(v.exe, args) };
}

/** scannerPath is used only as a cwd: reject empty-ish control characters. */
export function validateScannerPath(p: string): string | undefined {
  if (typeof p !== 'string' || /[\0\r\n]/.test(p) || p.length > 1024) { return 'saropaUtils.scannerPath is invalid'; }
  return undefined;
}

/**
 * cwd for the `dart run saropa_scan:saropa_scan` fallback. `dart run <pkg>:<exe>` resolves <pkg> from the pubspec in its cwd, and the
 * scanner package lives at <workspace>/tool/scanner, not at the workspace root, so running from the root always fails with
 * "Could not find package saropa_scan". An explicit `saropaUtils.scannerPath` always wins; only when it is empty and the
 * conventional folder has a pubspec that declares `name: saropa_scan` do we use it. `read` (pubspec text, or undefined when
 * unreadable) is injected so this stays pure and unit-testable.
 */
export function fallbackScannerCwd(root: string, scannerPath: string, read: (p: string) => string | undefined): string | undefined {
  if (scannerPath.trim() !== '') { return undefined; }
  const dir = path.join(root, 'tool', 'scanner');
  const text = read(path.join(dir, 'pubspec.yaml'));
  // WHY the name check: an unrelated workspace package at tool/scanner must not hijack the cwd (mere existence is not proof).
  // Same pattern as cli-build's parseScannerPubspec, kept local so core/ does not depend on the cli/ layer.
  return text !== undefined && SCANNER_NAME.test(text) ? dir : undefined;
}

/** `name: saropa_scan` as a top-level pubspec key (optional quotes and trailing comment). */
const SCANNER_NAME = /^name:\s*['"]?saropa_scan['"]?\s*(#.*)?$/m;

/**
 * Single source of truth for the cwd of EVERY scanner spawn (scan, dupes, fix, doctor, explain, exclude, catalog all funnel through
 * CliScannerClient.run). `planCwd` is undefined for resolved binaries (cwd = workspace root); otherwise it is the `scannerPath`
 * setting, which when empty falls back to <root>/tool/scanner so `dart run saropa_scan:saropa_scan` finds its pubspec.
 */
export function resolveRunCwd(root: string, planCwd: string | undefined, read: (p: string) => string | undefined): string {
  if (planCwd === undefined) { return root; }
  return fallbackScannerCwd(root, planCwd, read) ?? (planCwd ? path.resolve(root, planCwd) : root);
}

/** Appends setting guidance to a `dart run` "package not found" failure so the user knows how to fix it. */
export function actionableDartRunError(stderr: string): string {
  if (!/Could not find package/i.test(stderr)) { return stderr; }
  return `${stderr}
Set saropaUtils.scannerPath to the folder containing the saropa_scan pubspec.yaml (e.g. tool/scanner), or set saropaUtils.cli.path to an installed saropa_scan executable.`;
}
