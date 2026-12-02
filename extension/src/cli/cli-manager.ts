/** vscode side of CLI discovery: resolves once per window, offers the verified download, tracks the CLI version and compatibility. */
import * as fsp from 'fs/promises';
import * as vscode from 'vscode';
import { getSetting } from '../core/vscode-settings';
import { BuildPlan, BuildResult, planBuild, runBuild } from './cli-build';
import { CliResolution, DiscoveryDeps, assetKey, discoverCli, joinLike } from './cli-discovery';
import { describeAsset, downloadCli, manifestUrl } from './cli-manifest';
import { execStreaming, nodeBuildFs, nodeDiscoveryFs, nodeDownloadIo } from './cli-node';
import {
  blockersText, currentScanner, progressStep, progressTitle, setupButton, setupDeclined, setupDone, setupFailed, setupImpossible,
  setupPrompt, setupPromptDetail, showLogButton,
} from './cli-setup-messages';
import { cliCompatible, describeCli, rangeFromScannerVersion } from './policy';

const DECLINED_KEY = 'saropaUtils.cli.downloadDeclined';
/** Remembered answers to the one-time "Set up scanner (build from source)?" prompt (globalState, so it holds across workspaces). */
const BUILD_CONSENT_KEY = 'saropaUtils.cli.buildConsent';
const BUILD_DECLINED_KEY = 'saropaUtils.cli.buildDeclined';
const DOWNLOAD = 'Download';

export class CliManager {
  private resolved: Promise<CliResolution> | undefined;
  private version: string | undefined;
  private warned = false;

  /** `showLog` reveals the output channel from the build-failure notification; optional so existing construction keeps compiling. */
  constructor(private readonly ctx: vscode.ExtensionContext, private readonly log: (l: string) => void, private readonly showLog?: () => void) {}

  /** The range this extension was tested against (derived from package.json `scannerVersion`). */
  get range(): string | undefined { return rangeFromScannerVersion((this.ctx.extension.packageJSON as { scannerVersion?: string })?.scannerVersion); }

  private scannerVersion(): string { return (this.ctx.extension.packageJSON as { scannerVersion?: string })?.scannerVersion ?? '0.1.0'; }

  /** Forget the cached resolution (settings changed or a download finished). */
  reset(): void { this.resolved = undefined; }

  resolve(): Promise<CliResolution> {
    this.resolved ??= this.discover();
    return this.resolved;
  }

  /** `plan` feeds the build-related discovery fields; without it discovery behaves as before (no build step). */
  private deps(plan?: BuildPlan): DiscoveryDeps {
    return { platform: process.platform, arch: process.arch, extensionPath: this.ctx.extensionPath, storagePath: this.ctx.globalStorageUri.fsPath,
      settingPath: getSetting<string>('cli.path', ''), downloadDeclined: this.ctx.globalState.get<boolean>(DECLINED_KEY, false),
      legacyCommand: getSetting<string>('command', 'dart run saropa_scan:saropa_scan'), ...nodeDiscoveryFs(),
      builtPath: plan?.ok ? plan.out : undefined, buildAvailable: plan?.ok === true,
      buildDeclined: this.ctx.globalState.get<boolean>(BUILD_DECLINED_KEY, false),
      buildBlocker: plan && !plan.ok ? blockersText(plan.blockers) : undefined };
  }

  /** Probe Dart + scanner source once per resolution; cheap (a few stats and one small file read). */
  private probeBuild(): Promise<BuildPlan> {
    const roots = (vscode.workspace.workspaceFolders ?? []).map((f) => f.uri.fsPath);
    return planBuild({ platform: process.platform, extensionPath: this.ctx.extensionPath, storagePath: this.ctx.globalStorageUri.fsPath,
      workspaceRoots: roots, ...nodeDiscoveryFs(), ...nodeBuildFs() });
  }

  /**
   * Runs on the first resolve(), i.e. the first scan (or the activation status line), so setup needs no user command.
   * Order after the existing binary checks: build from source -> download -> dart run. Build comes first because the release
   * may 404; when the build cannot run, the fallback names exactly what is missing instead of failing with "Could not find package".
   */
  private async discover(): Promise<CliResolution> {
    const plan = await this.probeBuild();
    let r = await discoverCli(this.deps(plan));
    if (r.source === 'build' && plan.ok) { r = await this.offerBuild(plan); }
    if (r.source === 'download') { r = await this.offerDownload(plan); }
    if (r.source === 'dart-run') { this.explainFallback(plan); }
    if (r.warning) { this.log(`cli: ${r.warning}`); }
    this.log(`cli: ${describeCli(r.source, r.display, this.version)}`);
    return r;
  }

  /** Visible reason for landing on the slow fallback (never silent): what is missing, or that setup was declined. */
  private explainFallback(plan: BuildPlan): void {
    if (!plan.ok) { void vscode.window.showWarningMessage(setupImpossible(blockersText(plan.blockers))); return; }
    if (this.ctx.globalState.get<boolean>(BUILD_DECLINED_KEY, false)) { void vscode.window.showWarningMessage(setupDeclined()); }
  }

  /** Ask once (remembered either way), then build with a cancellable progress notification. Failure falls through to download. */
  private async offerBuild(plan: Extract<BuildPlan, { ok: true }>): Promise<CliResolution> {
    if (!this.ctx.globalState.get<boolean>(BUILD_CONSENT_KEY, false)) {
      const pick = await vscode.window.showInformationMessage(setupPrompt(), { modal: true, detail: setupPromptDetail(plan.source.dir, plan.source.version) }, setupButton());
      if (pick !== setupButton()) {
        await this.ctx.globalState.update(BUILD_DECLINED_KEY, true);
        return discoverCli(this.deps(plan));
      }
      await this.ctx.globalState.update(BUILD_CONSENT_KEY, true);
    }
    const res = await this.build(plan);
    if (res.ok) { void vscode.window.showInformationMessage(setupDone(res.version)); return discoverCli(this.deps(plan)); }
    this.log(`cli build: ${res.reason}: ${res.detail}`);
    void vscode.window.showWarningMessage(setupFailed(res), showLogButton()).then((c) => { if (c) { this.showLog?.(); } });
    // Not persisted: a failed build is retried next window (the cause, e.g. a network error in pub get, may be gone by then).
    return discoverCli({ ...this.deps(plan), buildDeclined: true });
  }

  /** The actual build inside withProgress; every Dart output line goes to the output channel. */
  private build(plan: Extract<BuildPlan, { ok: true }>): Thenable<BuildResult> {
    return vscode.window.withProgress({ location: vscode.ProgressLocation.Notification, title: progressTitle(plan.source.version), cancellable: true }, (progress, token) => {
      this.log(`cli build: ${plan.dart} in ${plan.source.dir} -> ${plan.out}`);
      return runBuild(plan, {
        exec: (exe, args, cwd) => execStreaming(exe, args, cwd, (l) => this.log(`  ${l}`), () => token.isCancellationRequested),
        cancelled: () => token.isCancellationRequested,
        mkdir: async (p) => { await fsp.mkdir(p, { recursive: true }); },
        removeDir: (p) => fsp.rm(p, { recursive: true, force: true }),
        rename: (a, b) => fsp.rename(a, b),
        step: (s) => progress.report({ message: progressStep(s) }),
      });
    });
  }

  /** Fetch the manifest, ask once (URL, size, SHA-256), verify, install. Declining remembers the choice and falls back to Dart. */
  private async offerDownload(plan?: BuildPlan): Promise<CliResolution> {
    const storage = this.ctx.globalStorageUri.fsPath;
    const io = // joinLike: install dir must match discovery's cache lookup (same joinLike) or a fresh download is never found.
    nodeDownloadIo(joinLike(storage, 'tmp'), (v) => joinLike(storage, 'cli', v));
    const res = await downloadCli({ ...io, confirm: async (asset) => {
      const pick = await vscode.window.showInformationMessage('Saropa Utils needs the saropa_scan scanner. Download it? It is verified against this SHA-256 before it is ever run.',
        { modal: true, detail: describeAsset(asset) }, DOWNLOAD);
      return pick === DOWNLOAD;
    } }, assetKey(process.platform, process.arch), manifestUrl(this.scannerVersion()));
    if (res.ok) { void vscode.window.showInformationMessage(`Saropa Utils: scanner ${res.version} downloaded and verified.`); return discoverCli(this.deps(plan)); }
    if (res.reason === 'declined') { await this.ctx.globalState.update(DECLINED_KEY, true); }
    // A missing release (404) is expected while scanner-v<ver> is unpublished and the build already had its turn: log it, don't pop a second warning.
    else { this.log(`cli download failed: ${res.message}`); }
    this.log(`cli download: ${res.reason}: ${res.message}`);
    // buildDeclined: the build step already ran (or was declined) before the download, so the next stop is the dart-run fallback.
    return discoverCli({ ...this.deps(plan), downloadDeclined: true, buildDeclined: true });
  }

  /**
   * Handler for `saropaUtils.setupScanner`: running it is consent, so earlier "no" answers (build and download) are cleared and
   * setup runs again immediately. Always ends with a visible message naming the scanner now in use (or the fallback reason).
   */
  async setup(): Promise<void> {
    await this.ctx.globalState.update(BUILD_DECLINED_KEY, false);
    await this.ctx.globalState.update(DECLINED_KEY, false);
    await this.ctx.globalState.update(BUILD_CONSENT_KEY, true);
    this.reset();
    const r = await this.resolve();
    // dart-run already showed its reason in explainFallback; repeating it would be noise.
    if (r.source !== 'dart-run') { void vscode.window.showInformationMessage(currentScanner(await this.describe())); }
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

