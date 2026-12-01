/**
 * Opt-in lookup of the latest published saropa_dart_utils (pub.dev). Off by default: nothing here runs unless
 * `saropaUtils.versionCheck.pubDev` is true. Cached for a day, one request per attempt, short timeout, no
 * identifying data sent (a plain GET of public package metadata), never awaited by the UI.
 */
import * as https from 'https';
import { UTILS_PACKAGE } from './pubspec-parse';
import { parseVersion } from './semver';

export const CACHE_MS = 24 * 60 * 60 * 1000;
export interface LatestCache { version?: string; at: number }

/** `latest.version` from the pub.dev package JSON; undefined when absent or not a plain version. */
export function parseLatest(json: string): string | undefined {
  try {
    const v = ((JSON.parse(json) as { latest?: { version?: unknown } }).latest?.version);
    return typeof v === 'string' && parseVersion(v) ? v : undefined;
  } catch { return undefined; }
}

/** True when the cached lookup is still fresh (a failed lookup is cached too, so a dead network is not retried each activation). */
export const cacheFresh = (c: LatestCache | undefined, now: number): boolean => !!c && now - c.at < CACHE_MS && now >= c.at;

export function fetchLatest(timeoutMs = 4000): Promise<string | undefined> {
  return new Promise((resolve) => {
    const req = https.get({ host: 'pub.dev', path: `/api/packages/${UTILS_PACKAGE}`, headers: { accept: 'application/json', 'user-agent': 'saropa-utils-vscode' } }, (res) => {
      if (res.statusCode !== 200) { res.resume(); resolve(undefined); return; }
      let body = '';
      res.setEncoding('utf8');
      res.on('data', (c: string) => { body += c; if (body.length > 2_000_000) { req.destroy(); resolve(undefined); } });
      res.on('end', () => resolve(parseLatest(body)));
    });
    req.setTimeout(timeoutMs, () => { req.destroy(); resolve(undefined); });
    req.on('error', () => resolve(undefined));
  });
}
