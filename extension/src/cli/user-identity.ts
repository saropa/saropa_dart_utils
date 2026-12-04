/** Reads from this machine what redaction has to hide: every spelling of the home directory and the account names. */
import * as fs from 'fs';
import * as os from 'os';
import { Home } from '../core/redact-paths';

/** The account record. It can be missing (a container running under an unnamed user id), which must not block a report. */
function account(): { username: string; homedir: string } | undefined {
  try { return os.userInfo(); } catch { return undefined; }
}

/** Where a home that is a link points; the native call also expands a Windows short name to the long one. */
function realPath(dir: string): string | undefined {
  try { return fs.realpathSync.native(dir); } catch { return undefined; }
}

/** Windows often sets TEMP with the account folder in its short form: that is the real short name, not a derived one. */
function shortHomes(env: NodeJS.ProcessEnv): string[] {
  return [env.TEMP, env.TMP].flatMap((t) => /^(.*[\\/][^\\/]*~\d[^\\/]*)(?=[\\/]AppData[\\/])/i.exec(t ?? '')?.[1] ?? []);
}

/** The folder name of a home, which often differs from the account name (a renamed Windows account keeps its old folder). */
const folderName = (dir: string): string => dir.split(/[\\/]+/).filter(Boolean).pop() ?? '';

/** The environment's home, the account record's home (they differ when HOME is overridden) and where each really lives. */
function homes(dir: string, record: string | undefined): string[] {
  const given = [dir, record].filter((d): d is string => !!d);
  return [...new Set([...given, ...given.flatMap((d) => realPath(d) ?? []), ...shortHomes(process.env)])];
}

/** Read per report, not at load time, so the redaction always matches the current process. */
export function userIdentity(): Home {
  const dir = os.homedir();
  const who = account();
  const aliases = homes(dir, who?.homedir);
  const users = [...new Set([who?.username ?? '', ...aliases.map(folderName)])].filter(Boolean);
  return { dir, platform: process.platform, aliases, users };
}
