/** Validation of the user-configured scanner command and safe spawn planning. Pure (no vscode); never uses a shell. */
import { splitCommand } from './cli';

export interface SpawnPlan { ok: boolean; exe: string; args: string[]; error?: string; display: string }

/** Characters a shell would interpret; refused anywhere in the command setting so nothing relies on shell semantics. */
const META = /[;&|<>`$(){}^%!*?\n\r\0]/;

/** Quote for display only (never for execution). */
export function formatCommandLine(exe: string, args: string[]): string {
  const q = (s: string): string => (/[\s"']/.test(s) || s === '' ? JSON.stringify(s) : s);
  return [exe, ...args].map(q).join(' ');
}

/** Parse + validate `saropaScanner.command`; the result is exe + args array, to be spawned with shell:false. */
export function validateCommand(command: string, platform: string = process.platform): { ok: boolean; exe: string; args: string[]; error?: string } {
  const fail = (error: string): { ok: false; exe: string; args: string[]; error: string } => ({ ok: false, exe: '', args: [], error });
  if (typeof command !== 'string' || command.trim() === '') { return fail('saropaScanner.command is empty'); }
  if (command.length > 1000) { return fail('saropaScanner.command is too long'); }
  if (/[\0\r\n]/.test(command)) { return fail('saropaScanner.command must be a single line without control characters'); }
  const [exe, ...args] = splitCommand(command);
  if (!exe) { return fail('saropaScanner.command is empty'); }
  const win = platform === 'win32';
  if (META.test(exe)) { return fail(`saropaScanner.command: executable contains shell metacharacters: ${exe}`); }
  for (const a of args) {
    if (META.test(a)) { return fail(`saropaScanner.command: argument contains shell metacharacters: ${a}`); }
  }
  if (win && /\.(cmd|bat)$/i.test(exe)) {
    return fail('saropaScanner.command: .cmd/.bat launchers are not supported (they need a shell); point it at an .exe such as dart.exe');
  }
  return { ok: true, exe, args };
}

/** Full plan: validated command plus the fixed CLI args, with the exact command line shown in the Execution screen. */
export function planSpawn(command: string, cliArgs: string[], platform: string = process.platform): SpawnPlan {
  const v = validateCommand(command, platform);
  if (!v.ok) { return { ok: false, exe: '', args: [], error: v.error, display: '' }; }
  const args = [...v.args, ...cliArgs];
  return { ok: true, exe: v.exe, args, display: formatCommandLine(v.exe, args) };
}

/** scannerPath is used only as a cwd: reject empty-ish control characters. */
export function validateScannerPath(p: string): string | undefined {
  if (typeof p !== 'string' || /[\0\r\n]/.test(p) || p.length > 1024) { return 'saropaScanner.scannerPath is invalid'; }
  return undefined;
}
