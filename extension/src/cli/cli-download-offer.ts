/** vscode side of the on-demand scanner download: asks once (URL, size, SHA-256), verifies, installs and remembers a "no". */
import * as vscode from 'vscode';
import { assetKey, joinLike } from './cli-discovery';
import { DownloadResult, describeAsset, downloadCli, manifestUrl } from './cli-manifest';
import { nodeDownloadIo } from './cli-node';
import { downloadFailed } from './scanner-notices';
import { warnBuildFailed } from './scanner-warning';

/** globalState key remembering that the download was declined. */
export const DECLINED_KEY = 'saropaUtils.cli.downloadDeclined';
/** Consent button; compared against the pick, so both places read it from here. */
const downloadButton = (): string => vscode.l10n.t('Download');

export interface DownloadOffer {
  ctx: vscode.ExtensionContext;
  log(line: string): void;
  /** Scanner version whose release manifest is fetched. */
  version: string;
  /** True when the user asked for this ("Set Up Scanner" or "Download scanner"), so a failure must be seen. */
  requested: boolean;
  /** Reveals the output channel from the failure warning. */
  showLog(): void;
}

type Failure = Extract<DownloadResult, { ok: false }>;

/** Remembers a decline; logs a failure and, when the user asked for the download, warns about it. */
async function notInstalled(o: DownloadOffer, res: Failure): Promise<false> {
  // A decline is the user's own answer: remembered, and not a failure to warn about.
  if (res.reason === 'declined') { await o.ctx.globalState.update(DECLINED_KEY, true); }
  else {
    o.log(`cli download failed: ${res.message}`);
    // Unasked (first scan), a missing release is expected while scanner-v<ver> is unpublished: the log is enough there.
    // Not awaited: discovery must not wait for the notification.
    if (o.requested) { void warnBuildFailed(downloadFailed(res.message), res.message, () => o.showLog()); }
  }
  o.log(`cli download: ${res.reason}: ${res.message}`);
  return false;
}

/** True when a verified scanner was installed. Every other outcome is logged; declining is also remembered. */
export async function offerDownloadedCli(o: DownloadOffer): Promise<boolean> {
  const storage = o.ctx.globalStorageUri.fsPath;
  // joinLike: install dir must match discovery's cache lookup (same joinLike) or a fresh download is never found.
  const io = nodeDownloadIo(joinLike(storage, 'tmp'), (v) => joinLike(storage, 'cli', v));
  const res = await downloadCli({ ...io, confirm: async (asset) => {
    const pick = await vscode.window.showInformationMessage(vscode.l10n.t('Saropa Utils needs the saropa_scan scanner. Download it? It is verified against this SHA-256 before it is ever run.'),
      { modal: true, detail: describeAsset(asset) }, downloadButton());
    return pick === downloadButton();
  } }, assetKey(process.platform, process.arch), manifestUrl(o.version));
  if (res.ok) { void vscode.window.showInformationMessage(vscode.l10n.t('Saropa Utils: scanner {0} downloaded and verified.', res.version)); return true; }
  return notInstalled(o, res);
}
