/** vscode side of CLI discovery: resolves once per window, offers the verified download, tracks the CLI version and compatibility. */
import * as vscode from 'vscode';
import { getSetting } from '../core/vscode-settings';
import { CliResolution, DiscoveryDeps, assetKey, discoverCli, joinLike } from './cli-discovery';
import { describeAsset, downloadCli, manifestUrl } from './cli-manifest';
import { nodeDiscoveryFs, nodeDownloadIo } from './cli-node';
import { cliCompatible, describeCli, rangeFromScannerVersion } from './policy';

const DECLINED_KEY = 'saropaUtils.cli.downloadDeclined';
const DOWNLOAD = 'Download';

export class CliManager {
  private resolved: Promise<CliResolution> | undefined;
  private version: string | undefined;
  private warned = false;

  constructor(private readonly ctx: vscode.ExtensionContext, private readonly log: (l: string) => void) {}

  /** The range this extension was tested against (derived from package.json `scannerVersion`). */
  get range(): string | undefined { return rangeFromScannerVersion((this.ctx.extension.packageJSON as { scannerVersion?: string })?.scannerVersion); }

  private scannerVersion(): string { return (this.ctx.extension.packageJSON as { scannerVersion?: string })?.scannerVersion ?? '0.1.0'; }

  /** Forget the cached resolution (settings changed or a download finished). */
  reset(): void { this.resolved = undefined; }

  resolve(): Promise<CliResolution> {
    this.resolved ??= this.discover();
    return this.resolved;
  }

  private deps(): DiscoveryDeps {
    return { platform: process.platform, arch: process.arch, extensionPath: this.ctx.extensionPath, storagePath: this.ctx.globalStorageUri.fsPath,
      settingPath: getSetting<string>('cli.path', ''), downloadDeclined: this.ctx.globalState.get<boolean>(DECLINED_KEY, false),
      legacyCommand: getSetting<string>('command', 'dart run saropa_scan:saropa_scan'), ...nodeDiscoveryFs() };
  }

  private async discover(): Promise<CliResolution> {
    let r = await discoverCli(this.deps());
    if (r.source === 'download') { r = await this.offerDownload(); }
    if (r.warning) { this.log(`cli: ${r.warning}`); }
    this.log(`cli: ${describeCli(r.source, r.display, this.version)}`);
    return r;
  }

  /** Fetch the manifest, ask once (URL, size, SHA-256), verify, install. Declining remembers the choice and falls back to Dart. */
  private async offerDownload(): Promise<CliResolution> {
    const storage = this.ctx.globalStorageUri.fsPath;
    const io = // joinLike: install dir must match discovery's cache lookup (same joinLike) or a fresh download is never found.
    nodeDownloadIo(joinLike(storage, 'tmp'), (v) => joinLike(storage, 'cli', v));
    const res = await downloadCli({ ...io, confirm: async (asset) => {
      const pick = await vscode.window.showInformationMessage('Saropa Utils needs the saropa_scan scanner. Download it? It is verified against this SHA-256 before it is ever run.',
        { modal: true, detail: describeAsset(asset) }, DOWNLOAD);
      return pick === DOWNLOAD;
    } }, assetKey(process.platform, process.arch), manifestUrl(this.scannerVersion()));
    if (res.ok) { void vscode.window.showInformationMessage(`Saropa Utils: scanner ${res.version} downloaded and verified.`); return discoverCli(this.deps()); }
    if (res.reason === 'declined') { await this.ctx.globalState.update(DECLINED_KEY, true); }
    else { void vscode.window.showWarningMessage(`Saropa Utils: scanner download failed: ${res.message}`); }
    this.log(`cli download: ${res.reason}: ${res.message}`);
    return discoverCli({ ...this.deps(), downloadDeclined: true });
  }

  /** Command `saropaUtils.downloadCli`: clears an earlier "no" and offers again. */
  async retryDownload(): Promise<void> {
    await this.ctx.globalState.update(DECLINED_KEY, false);
    this.reset();
    await this.resolve();
  }

  /** Called with the version `doctor` reports; warns once per session when it is outside the tested range. */
  noteVersion(v: string | undefined): void {
    this.version = v;
    if (v && !cliCompatible(v, this.range) && !this.warned) {
      this.warned = true;
      void vscode.window.showWarningMessage(`Saropa Utils: scanner ${v} is outside the range this extension was tested with (${this.range}). Results may be wrong; update the extension or the scanner.`, 'Download scanner')
        .then((c) => { if (c) { void this.retryDownload(); } });
    }
  }

  /** `bundled with the extension (linux-x64), version 0.2.0` for the Report screen and tooltips. */
  async describe(): Promise<string> {
    const r = await this.resolve();
    const bad = this.version && !cliCompatible(this.version, this.range) ? ` (outside tested range ${this.range})` : '';
    return `scanner: ${describeCli(r.source, r.display, this.version)}${bad}`;
  }
}

