/**
 * Release manifest (`saropa_scan-manifest.json`, see plans/scanner/RELEASE_PIPELINE.md) parsing and download verification (pure; fs/http are injected).
 * Shape: { version, tag, urlPattern, assets: { "<os>-<arch>": { file, url, sha256, size } } } (os = linux/macos/windows).
 * Also tolerated: { "version": "0.2.0", "assets": [ { "platform": "linux-x64", "url": "https://...", "sha256": "<64 hex>", "size": 123 } ] }
 * or "assets"/"platforms" as an object keyed by platform key.
 */
/** Scanner releases are tagged `scanner-vX.Y.Z`; `releases/latest` could point at another kind of release, so pin the bundled version's tag. */
export const manifestUrl = (scannerVersion: string): string =>
  `https://github.com/saropa/saropa_dart_utils/releases/download/scanner-v${scannerVersion}/saropa_scan-manifest.json`;
export const MAX_MANIFEST_BYTES = 256 * 1024;
export const MAX_BINARY_BYTES = 200 * 1024 * 1024;

export interface CliAsset { version: string; platform: string; url: string; sha256: string; size?: number }

const SHA = /^[0-9a-f]{64}$/i;
const isRec = (v: unknown): v is Record<string, unknown> => !!v && typeof v === 'object' && !Array.isArray(v);

/** https only, no credentials, no localhost or raw IPs: release assets come from public hosts. */
export function isAllowedDownloadUrl(u: string): boolean {
  let url: URL;
  try { url = new URL(u); } catch { return false; }
  if (url.protocol !== 'https:' || url.username || url.password || url.port) { return false; }
  const h = url.hostname.toLowerCase();
  return h !== 'localhost' && !/^\d+(\.\d+){3}$/.test(h) && !h.includes(':') && h.includes('.');
}

function toAsset(version: string, platformHint: string | undefined, raw: unknown): CliAsset | undefined {
  if (!isRec(raw)) { return undefined; }
  const platform = typeof raw.platform === 'string' ? raw.platform
    : typeof raw.os === 'string' && typeof raw.arch === 'string' ? `${raw.os}-${raw.arch}` : platformHint;
  const sha = typeof raw.sha256 === 'string' ? raw.sha256.trim().toLowerCase() : '';
  if (!platform || typeof raw.url !== 'string' || !SHA.test(sha) || !isAllowedDownloadUrl(raw.url)) { return undefined; }
  const size = typeof raw.size === 'number' && Number.isFinite(raw.size) && raw.size > 0 ? raw.size : undefined;
  return { version, platform, url: raw.url, sha256: sha, size };
}

/** All valid assets; malformed entries are dropped, never trusted. Undefined when the document is not a manifest. */
export function parseManifest(text: string): { version: string; assets: CliAsset[] } | undefined {
  if (text.length > MAX_MANIFEST_BYTES) { return undefined; }
  let o: unknown;
  try { o = JSON.parse(text); } catch { return undefined; }
  if (!isRec(o) || typeof o.version !== 'string') { return undefined; }
  const list = o.assets ?? o.platforms;
  const assets: CliAsset[] = Array.isArray(list)
    ? list.map((a) => toAsset(o.version as string, undefined, a))
    : isRec(list) ? Object.entries(list).map(([k, a]) => toAsset(o.version as string, k, a)) : [];
  return { version: o.version, assets: assets.filter((a): a is CliAsset => !!a) };
}

export const pickAsset = (assets: CliAsset[], platformKey: string): CliAsset | undefined => assets.find((a) => a.platform === platformKey);

export interface DownloadDeps {
  fetchText(url: string, maxBytes: number): Promise<string>;
  /** Streams `url` to `dest`; rejects when more than `maxBytes` arrive. */
  fetchToFile(url: string, dest: string, maxBytes: number): Promise<void>;
  sha256File(p: string): Promise<string>;
  /** Shows URL, size and SHA-256; true only when the user agrees. */
  confirm(asset: CliAsset): Promise<boolean>;
  /** Moves into place and marks executable; returns the final path. */
  install(tmp: string, asset: CliAsset): Promise<string>;
  remove(p: string): Promise<void>;
  tmpPath(asset: CliAsset): string;
}

export type DownloadResult =
  | { ok: true; exe: string; version: string }
  | { ok: false; reason: 'declined' | 'no-asset' | 'bad-manifest' | 'hash-mismatch' | 'failed'; message: string };

/** manifest -> asset -> consent -> download -> verify SHA-256 -> install. An unverified file is deleted and never installed. */
export async function downloadCli(d: DownloadDeps, platformKey: string, manifestUrl: string): Promise<DownloadResult> {
  try {
    const m = parseManifest(await d.fetchText(manifestUrl, MAX_MANIFEST_BYTES));
    if (!m) { return { ok: false, reason: 'bad-manifest', message: 'The release manifest could not be read.' }; }
    const asset = pickAsset(m.assets, platformKey);
    if (!asset) { return { ok: false, reason: 'no-asset', message: `No scanner build for ${platformKey} in the release manifest.` }; }
    if (!(await d.confirm(asset))) { return { ok: false, reason: 'declined', message: 'Download declined.' }; }
    const tmp = d.tmpPath(asset);
    await d.fetchToFile(asset.url, tmp, MAX_BINARY_BYTES);
    if ((await d.sha256File(tmp)).toLowerCase() !== asset.sha256) {
      await d.remove(tmp);
      return { ok: false, reason: 'hash-mismatch', message: 'The downloaded file does not match the published SHA-256; it was deleted and not run.' };
    }
    return { ok: true, exe: await d.install(tmp, asset), version: asset.version };
  } catch (e) {
    return { ok: false, reason: 'failed', message: e instanceof Error ? e.message : String(e) };
  }
}

export function describeAsset(a: CliAsset): string {
  const mb = a.size ? `${(a.size / 1048576).toFixed(1)} MB` : 'size unknown';
  return `saropa_scan ${a.version} (${a.platform})\n${a.url}\n${mb}\nSHA-256 ${a.sha256}`;
}
